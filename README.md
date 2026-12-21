<p align="center"><img src="docs/banner.jpg" width="100%" alt="On a rock above a stormy sea, The Hammer of Faith is the beam of a pair of scales: Mageblood in one pan, Headhunter in the other, heavier, and Kalandra's Touch below. PoB Verdict is carved in the rock."></p>

# PoB Verdict: ask an AI about your Path of Exile 2 build

**PoB Verdict connects Claude, Codex or any MCP client to your own Path of Building (PoE2).** Ask about your Path of Exile 2 build in plain words: which item to wear, what to upgrade first, where the next passive points go. Every number in the answer is computed by Path of Building itself, on your PC.

**Copy this, give it to Claude Code or Codex, and ask about your build:**

```text
Install PoB Verdict for me: follow https://raw.githubusercontent.com/Swih/pob-verdict/main/INSTALL.md
Then tell me how to give you my Path of Exile 2 build.
```

<p align="center">
  <a href="https://github.com/Swih/pob-verdict/releases/latest"><img alt="Latest release" src="https://img.shields.io/github/v/release/Swih/pob-verdict?style=flat-square&label=release&labelColor=1a2028&color=b3161d"></a>
  <a href="https://github.com/Swih/pob-verdict/actions/workflows/pob-canary.yml"><img alt="Tested against the newest PoB" src="https://img.shields.io/github/actions/workflow/status/Swih/pob-verdict/pob-canary.yml?branch=main&style=flat-square&label=newest%20PoB&labelColor=1a2028"></a>
  <img alt="Path of Exile 2" src="https://img.shields.io/badge/Path%20of%20Exile-2-b3161d?style=flat-square&labelColor=1a2028">
  <a href="LICENSE"><img alt="MIT license" src="https://img.shields.io/github/license/Swih/pob-verdict?style=flat-square&labelColor=1a2028&color=5b6b7d"></a>
</p>
<p align="center"><a href="#install">Install</a> · <a href="#things-to-ask">Things to ask</a> · <a href="#tools">Tools</a> · <a href="#questions-players-ask">Questions players ask</a> · <a href="#troubleshooting">Troubleshooting</a></p>

## What an answer looks like

You give it a build (a PoB code, a pobb.in link, or a build saved in Path of Building), the items you found, and your conditions.

<p align="center"><img src="docs/verdict.svg" width="100%" alt="Question: which weapon should I use against bosses, keeping my resistances capped? Storm Song gives 3.2% more DPS. Cinder Pillar gives 32.8% but cold resistance falls to 38%. Glass Song loses 13.3%. Verdict: Cinder Pillar with the Frost Loop ring from the stash, 32.8% more DPS with resistances capped."></p>

The best weapon on paper broke a resistance cap, and a ring already in the stash fixed it. The build, the items and the question are [in this repository](evals/weapon-choice/prompt.md): run it yourself.

**What to buy, and the link to find it.** *"What should I buy next? Give me the trade links."*

<p align="center"><img src="docs/trade.svg" width="100%" alt="What a good rare adds to the test build, slot by slot: wand 124% more DPS, focus 55%, amulet 50%, ring 17%, jewel 6%. The search gives a ring with +1 to Level of all Spell Skills, 35% increased Spell Damage and 28% increased Fire Damage a weighted sum of 22.1. Path of Building measures 23.0% more DPS."></p>

For any slot (rings, bows, armour, jewels, Time-Lost jewels…), you get a link to the trade site with a weighted search made for your build. Each line counts for what one point of it gives you in Path of Building, so the **Sum** shown on a listing is about its gain in %. The answer says what your current item counts for, so you know the sum to beat, and the search already asks for the resistances and attributes you would lose. A link covers the whole item category, since the site finds nothing when a search names a base; a base chosen for its implicit (a quiver, a ring) is found by that implicit. On a weapon, the answer says what each base adds to the sum: on 20 real daggers, the Sum with that offset followed Path of Building's gain at 0.95 (correlation), about 2 points off. Paste the item you like and Path of Building gives the exact gain. Links open on www.pathofexile.com/trade2 (pathofexile2.com/trade on request, remembered). You open the link: PoB Verdict never contacts the trade site.

**Sure gains first.** *"Rate my gear. What is the one upgrade that pays most?"*

```
Biggest sure gain: Amulet (Sun Charm, Gold Amulet, 29/100). The same affixes at their best tier give
+27.4% CombinedDPS at an average roll, +27.4% at the top roll (EHP +5.1%). On it, the affix to upgrade
first: +1 to Level of all Spell Skills (T3 of 3, 33% of the best roll): +27.4% at the best tier's top roll.
```

Each affix also comes with what it is worth to your build, and the ones you cannot drop: here the amulet's +40 Intelligence, without which a gem's requirement is no longer met.

**What the best players do.** *"Compare me with the top players of my class."*

PoB Verdict gives you the poe.ninja page already filtered on your class and main skill. You open 3 or 4 characters near the top and click their copy button: the codes are collected from the clipboard as you copy them, with nothing to paste. The answer lists what they share and you lack (supports, notables, uniques, gear affixes), **what each one would give your build**, and what only you have.

The assistant can then equip the winning combination and save it as a new build. You open it in Path of Building and check the numbers yourself.

## Why use it

- **Real PoB numbers.** PoB's own engine does the maths. Nothing is reimplemented or guessed.
- **Decisions, not stat dumps.** It compares several items under the same combat config and your constraints (capped resistances, spirit, minimum life…). It shows why the raw DPS winner can be the wrong choice, and which item you already own fixes it.
- **Everything a min-maxer touches.** Items, passives (up to a full respec), support gems, combat config (charges, buffs, enemy state, boss type), and side-by-side comparison of two builds. Any change can be tried without touching your build first.
- **PoB's item knowledge, ranked for you.** Every unique that fits a slot, every affix that can roll on a base, each one computed for your build. Then it builds the realistic rare you should look for, and sizes the upgrade.
- **Your own PoB, kept up to date.** PoB Verdict plugs into the Path of Building installed on your PC:
  - when a newer PoB is out, it tells you first and offers to update yours: say yes, and `pob_update` has PoB update itself, with its own updater (it never closes a PoB you have open);
  - when PoB updates, the next question runs on the new version, your build still loaded;
  - after a game patch, the new skills and items can take days to reach a PoB release: `pob_update` can use PoB's development data until your PoB has them;
  - new skills whose data PoB has not finished (a 1.0 Cyclone shows a third of its damage) are completed from the skill's own types, and the answer says so;
  - it checks at startup that everything it uses still exists in your PoB. If a brand new release changed too much, it runs the last release it was tested with until PoB Verdict is updated;
  - an automatic test runs every day against the newest PoB release and PoB's dev branch.
- **Private and respectful of GGG's terms.** No account, no `POESESSID`, no request to pathofexile.com or to the trade site (it gives you links, you open them), no telemetry.

## Requirements

- Windows 10 or 11
- An MCP client: [Claude Code](https://claude.com/claude-code), [Codex](https://developers.openai.com/codex), [Claude Desktop](https://claude.ai/download), or any other
- [Path of Building Community (PoE2)](https://github.com/PathOfBuildingCommunity/PathOfBuilding-PoE2/releases/latest): the installer below gets it for you when it is missing

Nothing else: no Node.js, no Git, no administrator rights.

## Install

The prompt at the top does it all. Or do it yourself: open PowerShell (Start menu, type `powershell`), paste this line and press Enter.

```powershell
irm https://raw.githubusercontent.com/Swih/pob-verdict/main/install.ps1 | iex
```

It takes about 15 seconds. It adds PoB Verdict to Claude Code and to Codex, whichever you have, then starts it once to check that it works with your Path of Building:

```
[OK] PoB Verdict 0.42.0 is in C:\Users\you\.pob-verdict\app-0.42.0
[OK] It runs, with Path of Building 0.27.0
[OK] Added to Claude Code (the app's Code tab and the terminal)
[OK] Added to Codex

Next: open a NEW conversation in Claude Code (Claude app: the Code tab) or Codex (not the one you are in) and say:
  Here is my Path of Exile 2 build: <your PoB code or pobb.in link>. What should I upgrade first?
```

No Path of Building on this PC, or an old one? It offers to install or update it: press Y. A line that starts with `[TO DO]` or `[PROBLEM]` says what you have to do, with the link. Then run the same command again.

### Update or repair

The same command. The AI tells you when a newer PoB Verdict or Path of Building is out, and offers to update it. Open a **new** conversation afterwards.

### Claude Desktop, for its chat

The command above covers the **Code** tab. For the chat:

1. Download **`pob-verdict.mcpb`** from the [latest release](https://github.com/Swih/pob-verdict/releases/latest).
2. Double-click it, or drag it onto Claude Desktop's **Settings > Extensions** page, then select **Install**.
3. Open a new conversation and paste a PoB code or a pobb.in link. The first answer can take a minute: the engine's Node.js is downloaded, only once.

### Another MCP client

Run the command above, then add a stdio server to your client. Here for a client with a JSON config, with your own user name:

```json
{
  "mcpServers": {
    "pob": { "command": "cmd", "args": ["/d", "/c", "call", "C:\\Users\\you\\.pob-verdict\\launch.cmd"] }
  }
}
```

With Git, the usual plugin commands work too: `claude plugin marketplace add Swih/pob-verdict` then `claude plugin install pob-verdict@swih`, or `codex plugin marketplace add Swih/pob-verdict` then `codex plugin add pob-verdict@swih`. To run a clone, see [Development](#development).

### Uninstall

`claude plugin uninstall pob-verdict@swih`, `codex plugin remove pob-verdict@swih`, then delete the folder `%USERPROFILE%\.pob-verdict`.

PoB Verdict is also listed in the official [MCP Registry](https://registry.modelcontextprotocol.io) (`io.github.Swih/pob-verdict`) and on [Glama](https://glama.ai/mcp/servers/Swih/pob-verdict).

## Things to ask

- *"Load https://pobb.in/… and audit my build. Defences first."*
- *"Compare these items for my weapon slot against a pinnacle boss, keeping resistances capped."* Paste the items as copied in game with Ctrl+C.
- *"What should I buy next? Give me trade links for rings and jewels, 2 divines at most."*
- *"Headhunter or Mageblood?"* On the test build: Mageblood, with 7.0% more DPS and 12.0% more EHP. Headhunter gives 6.3% EHP, and PoB does not count the modifiers it steals.
- *"What are my 5 best passive points for more Energy Shield, within 4 points?"*
- *"If I swap Raw Power for the life cluster next to it, what do I gain and lose?"*
- *"Which support should replace Rapid Attacks on my main skill, against a pinnacle boss?"*
- *"What does my DPS assume? Show me the config, and how much I lose without Shock and Frenzy charges."*
- *"Where does my crit chance come from? Which passives and items give the most?"*

<details>
<summary><b>More questions</b>: uniques, respecs, leveling, orbs, weapon sets, jewels, game rules</summary>

- *"Compare my build with this one: https://pobb.in/… What do they do differently, and what explains the DPS gap?"*
- *"Is there a unique body armour that beats mine without losing my resistance caps?"*
- *"Respec 8 points for more boss DPS without losing life or energy shield. Which points go, which come?"*
- *"I'm about to level up 5 times: where do the new points go?"*
- *"What should I look for on my next gloves? Build me a realistic ideal pair and tell me what it would give."*
- *"What is each piece of my build worth? What could I drop?"*
- *"My weapon set 2 has free passives: where should they go?"*
- *"Which socket is best for this Time-Lost jewel?"*
- *"Compare me with the top players of my class: what do they all have that I don't, and what would it give me?"*
- *"Here is what poe.ninja shows for my class in this league (pasted): what do I lack, and is any of it worth it for my build?"*
- *"Respec 12 points, exact search this time."* The exact method solves the tree as an integer program and checks the result in PoB against the step-by-step search.
- *"My cold resistance is uncapped: what is the cheapest respec that fixes it?"* `repair: true` meets every broken constraint at the least cost; what the passives within reach cannot give is left to gear, and the rest is still repaired.
- *"Is an Exalted Orb on these gloves worth it? And a Chaos Orb on my boots?"* Every modifier that can come out, what it gives your build, and what you can lose.
- *"Here are three builds of players I like (pobb.in links): what do they run that I don't?"*
- *"I'm starting this build from level 1: in what order do I take the passives, and when do the gems and uniques come in?"*
- *"Load my build 'Deadeye boss' from PoB."* Edit it in Path of Building, save, and the next answer uses the saved version.
- *"How long does freeze last in PoE2? What is the armour formula?"* Answered from PoB's game data, not from PoE1 memory.
- *"Equip the winner and save the build as 'boss variant'."* It then shows up in Path of Building's build list.

</details>

In Claude Code and Codex, the `min-max` skill loads by itself when you talk about your build. Other MCP clients get two prompts instead: **`decide_gear`** (choose between items) and **`audit_build`** (a guided review).

## Tools

33 tools: read a build, explain any number, rate gear, compare items, make trade searches, rank the listings you copy, rank uniques, affixes and support gems, plan passives and respecs, plan the leveling, compare with top players. You never call them by name: you ask, the assistant picks.

<details>
<summary><b>Every tool, one by one</b></summary>

| Tool | What it does |
|---|---|
| `pob_load_build` | Load the PoB code you copied (`clipboard`), a PoB code, a link (pobb.in, Maxroll, pob.codes, poe2db, pastebin, rentry), a `.xml` file, raw XML, or a build saved in your PoB Builds folder (by name, or the last one saved). It says when the numbers saved in the build differ from your PoB's today, and which worn items PoB dropped because the game renamed their base. A saved build is read again when you save it in PoB; if you changed it here too, you are warned instead |
| `pob_new_build` | Start from a class, ascendancy and level |
| `pob_summary` | What makes the numbers wrong, first: a main skill PoB computes no damage for (and the skills it does), Spirit overdrawn and by what, quest rewards not counted, the situations your build is made for that the config leaves off with what each is worth. Then the main skill, key stats, PoB's own sidebar and warnings, the enemy the numbers are computed against, the config options you changed, whether the skill can be cast nonstop on your mana, passive points used and available, the skills Full DPS adds up, and the assumptions to question (an enemy state no skill in the build causes, custom modifiers and what they are worth, an ailment effect typed in by hand against PoB's own value, the enemy distance left at PoB's default with the damage at 4 to 10 m, gems this PoB has no data for, jewels in sockets that are not allocated, item lines PoB cannot read) |
| `pob_get_skills` / `pob_get_items` | Skill groups and gems (with their level after +level modifiers, the part of the skill PoB computes and its stages), equipped items |
| `pob_config` | Read the combat config (what the DPS assumes) and what each option you changed is worth in DPS and EHP, find options, change them |
| `pob_search_tree` | Find passives by name or stat, with their point cost and the config option behind each condition, or list your allocated tree |
| `pob_compare_gear` | Choose between items (pasted, or uniques by name) under constraints against a chosen enemy, and find the owned item that restores a broken cap; the verdict states what the choice costs (an off-hand taken out, energy shield, mana, an anoint or a granted skill) |
| `pob_what_if` | Compare up to 25 changes without applying them: passives, a respec plan, items, gems, config, or any mix in one scenario; the mana per second of the skill that deals the damage when the main skill is a "Load" or a buff; the passives and skills an item swap loses (an amulet's anoint); at the current level or one the player will reach; optionally the gem levels and modifier totals that moved, to say why |
| `pob_suggest_gems` | Rank every support gem that fits a skill, added or in place of one, each one computed in PoB, what each support already there is worth, and the best pair when one of them is worth nothing |
| `pob_explain` | Why a number is what it is: PoB's own formula for any output (DPS, average hit, crit, life, resistances, EHP…) or modifier (penetration…), every modifier behind it with its source (passive, item, gem, config), and for DPS the enemy side (resistance, penetration, shock); under your current config or a corrected one |
| `pob_suggest_nodes` | Best passive points per point for any stat, each one computed in PoB: what the node adds by itself, and what is left of the gain without the enemy states of your config. Ascendancy nodes are ranked apart, with the points left |
| `pob_optimize_tree` | Respec: frees the points worth least and spends them (plus new points) where they are worth most, step by step on the real tree, keeping your constraints and, by default, your life, energy shield and EHP; a defensive respec keeps as much damage (Full DPS when the build uses it) as it can, or within a limit you set; keystones stay unless you allow it. Returns a plan to test with `pob_what_if` or apply with `pob_apply tree_plan`, with the gold the refund costs. When most of the gain needs an enemy state of your config (Shocked…), a second plan that pays without it comes with it. `allocate` fits nodes you want (a jewel socket) by freeing what they cost. `method: "exact"` also solves the tree as an integer program (HiGHS) on the values PoB measures, checks it in PoB, keeps the better of the two plans and says what that proves (`guarantee`: solver finished or stopped at its time limit). `repair: true` fixes what is broken now (an uncapped resistance, an attribute requirement, Spirit, a minimum) at the least cost; the stats the passives within reach cannot give are named and left as they are, and the others are still repaired. New attribute nodes take the attribute the requirements lack most |
| `pob_find_items` | Search PoB's uniques and base types by name, mod text, slot or level; base types by kind (Evasion/Energy Shield…), highest level first |
| `pob_rank_uniques` | Try every unique that fits a slot and rank them for your build, under your constraints. A weapon slot keeps your weapon type; `Jewel` takes the socket a jewel search would |
| `pob_gear_score` | Rate each equipped rare out of 100 (every affix against the best tier of its group), say what each affix is worth to your build, and measure a better copy of the item: the surest upgrades, since nothing else in the build changes. Each slot comes with a trade search link for that better copy, weighted by what each affix is worth to you and keeping your resistance caps; you open it yourself |
| `pob_trade_search` | A trade site link for any slot, jewels and Time-Lost jewels included: a weighted search where the sum is the item's gain in % for your build, with the sum to beat, the best sum possible, the ideal item, what the new item must bring (resistances, attributes, Spirit, movement speed), your budget, your own minimums and the lines you have no use for. Without a slot, every slot is ranked by what a good rare would give (four right affixes of common tiers, not a perfect item). The sum counts essence and desecrated lines, and on a weapon each base gets its offset. Test items check the sum against PoB. `unique` weighs the rolls of one unique. You open the link yourself |
| `pob_rank_listings` | Copy a results page of the trade site (Ctrl+A, Ctrl+C), or several items with Ctrl+C: each listing is computed in PoB in place of your item, with your runes and not the seller's, and ranked. It says what each step up in price buys, which stronger ones break a resistance cap, and which lines PoB cannot read. It reads your clipboard, never the site |
| `pob_rank_mods` | What each affix that can roll on the base is worth for your build, in that slot; a better tier of a mod the item already has replaces it. Also every notable an amulet can be anointed with, every rune or soul core for a socket, and every notable a Megalomaniac can give (`notables`), with a trade link for the best ones |
| `pob_jewel_sockets` | Try a jewel (pasted, or one you already have in a socket) in every socket of the tree: the allocated ones first, the others with the points they cost. Radius jewels are computed with the passives in their radius |
| `pob_worth` | What each piece of the build is worth: every item, jewel, skill group, support, notable, keystone and config option you changed, taken out alone and measured in DPS and EHP. Also the pieces the objective is better without, and those PoB counts nothing for |
| `pob_weapon_sets` | PoE2 weapon set passives: each set computed apart, the third one of the Master at Arms included (stats, the skills it enables, what each of its passives is worth), and a plan for the free points of each set. `pob_apply` and `pob_what_if` take a `weapon_set` to allocate on one set |
| `pob_meta` | Compare your build with the best players of your class and skill: it gives the poe.ninja link to open, collects the PoB codes you copy there, and returns one line per player, what they share that you lack (supports on your main skill, notables, keystones, uniques, anoints, gear affixes), each one measured in PoB for your build, and what only you have. Also takes builds you give (codes or links), or the page's statistics copied as text. PoB Verdict never fetches poe.ninja |
| `pob_orb_value` | What an Exalted, Chaos, Regal, Augmentation or Transmutation orb does to an item: every modifier it can add (or remove), what it is worth to your build in damage and EHP, and how many of the results help or hurt. No chances: PoB knows what can roll on a base, not how often. Omens that pick prefix, suffix or the lowest modifier, and Greater/Perfect orbs' minimum level. No prices |
| `pob_leveling` | Leveling plan: the order to take the build's passives in from the class start, always connected, best value per point first, with the character level each point comes at (quest points included); the ascendancy by trial; gems and uniques by required level; the quest rewards |
| `pob_mechanics` | PoE2 rules as this PoB computes them, from its game data: resistance, block, evasion and deflection caps, the armour formula, energy shield recharge, crit bonus, ailment damage and durations, stun, enemy values, the resistance penalty by act, quest rewards, respec gold; `query` keeps only the facts and constants that name its words |
| `pob_craft_item` | Make a realistic rare (3 prefixes, 3 suffixes, real tiers) to test as an upgrade, with a trade search link for a copy at least as good; a lower tier by its id gives the minimum of a trade search |
| `pob_compare_builds` | Compare your build with another: stats, gems and their levels, config, each item that differs (line by line), each notable and ascendancy node that differs, and what each is worth in your build, the other whole tree included |
| `pob_apply` | Change config and gems, equip items, allocate or remove passives, apply a respec plan, add skills, set the main skill (and which skill of a multi-skill gem), the part or the stages of a skill, or the level, convert an old passive tree to the newest game version and list what is lost. All or nothing: if one change fails, the build is left as it was |
| `pob_undo` | Take back the last change (`pob_apply`, `pob_config set`, or loading another build), up to 30 steps |
| `pob_export` | Get the PoB code, or save the variant into your PoB Builds folder |
| `pob_status` | Which PoB computes the numbers, its version, the compatibility check, and whether a newer PoB Verdict is out |
| `pob_update` | Have your PoB update itself to the newest release. Also: use PoB's development data for a new patch (`dev`), go back to your PoB (`installed`), or say where a portable PoB is (`folder`). The build stays loaded |

</details>

Comparison tools never change your build. Changes happen only through `pob_apply` and `pob_config set`, and `pob_undo` takes them back. Nothing is written to disk unless you ask for a save, and an existing file is never overwritten without confirmation.

## Privacy and network

PoB Verdict runs entirely on your PC. It makes only three kinds of network request:
- it downloads the build links **you** give it (pobb.in, maxroll.gg, pob.codes, poe2db.tw, pastebin.com, rentry.co);
- it asks GitHub, at most once an hour, for the newest version of Path of Building and of PoB Verdict. It downloads PoB's files only for PoB's development version, or when your PoB is too new for PoB Verdict (each one checked against its git hash, kept in `%LOCALAPPDATA%\pob-verdict`). Your own PoB downloads its updates itself;
- it downloads Node.js once from nodejs.org, checked against its published hash, when your PC has none that fits. It stays in `%USERPROFILE%\.pob-verdict`.

The clipboard is read only when you ask for it: once for `pob_load_build clipboard`, or for 15 minutes at most while `pob_meta clipboard` collects the builds you copy. Only texts that decode as a PoE2 PoB code are kept, in memory; anything else is ignored at once.

It never contacts pathofexile.com or poe.ninja and never asks for or reads your session cookie. `pob_meta` builds a link you open yourself and reads what you copy; PoB Verdict is not affiliated with poe.ninja. The trade links of `pob_trade_search`, `pob_gear_score` and `pob_craft_item` are only written (a search on the trade site is its own address): you open them in your browser if you want. Builds given to `pob_meta` are read like `pob_load_build` reads them (codes, or pobb.in / pastebin / rentry links). Set `POB_MCP_OFFLINE=1` to skip GitHub as well.

## Configuration (optional)

<details>
<summary><b>Environment variables</b></summary>

| Variable | Use |
|---|---|
| `POB_MCP_POB_DIR` | Use another PoB (PoE2) install folder, or a git checkout of PathOfBuilding-PoE2 |
| `POB_MCP_CHANNEL` | `installed` (default) or `dev`, until `pob_update` sets one |
| `POB_MCP_POB_FLAGS_ONLY=1` | Do not complete the data of new skills: show exactly what PoB shows |
| `POB_MCP_DATA_DIR` | Where PoB Verdict keeps its settings and its copies of PoB |
| `POB_MCP_BUILDS_DIR` | Where saved builds go (default: `Documents\Path of Building (PoE2)\Builds`) |
| `POB_MCP_OFFLINE=1` | Never contact GitHub; use the PoB already on this PC |
| `POB_MCP_DEBUG=1` | Print Path of Building's console output to stderr |

With Claude Code, add `-e NAME=value` to `claude mcp add`. In the Claude Desktop extension, the same options are in the extension's settings.

</details>

## Questions players ask

**Can an AI read my Path of Building code?** On its own, badly: the code is a compressed file, and a chatbot guesses the maths. With PoB Verdict the AI opens the build in Path of Building and reads the real numbers.

**Does it work with ChatGPT?** With Codex, OpenAI's coding app, yes. Not on the ChatGPT website: PoB Verdict runs on your PC, and the website cannot reach it.

**Does it touch the game or my account?** No. It reads a build and runs Path of Building. It never opens, reads or controls the game, and never contacts pathofexile.com.

**Does it look up prices or buy items?** No. It writes trade searches weighted for your build and gives you the links. You open them, and you choose.

**Does it work for Path of Exile 1?** No, Path of Exile 2 only.

**Is it free?** Yes, MIT license. Your AI app may need its own subscription.

**Do I need to know how to code?** No. Paste the prompt at the top into Claude Code or Codex, or double-click the extension for Claude Desktop.

**My PoB does not know the new skills or items. What now?** Ask *"is my PoB up to date?"*. PoB Verdict tells you, and can have PoB update itself.

## Limitations

<details>
<summary><b>What it does not do, and what to keep in mind</b></summary>

- Windows only, like Path of Building. Path of Exile 2 only.
- Weapon swap: an item in a `Swap` slot only counts for skills on weapon set 2 (`Set 3`: on set 3), as in PoB; the comparison tools say so. A two-handed weapon takes the off-hand out, as in PoB.
- `pob_suggest_nodes` skips attribute nodes (Str/Dex/Int choice) as targets. `pob_optimize_tree` is a greedy search computed in PoB by default. `method: "exact"` is optimal for the node values PoB measures, but values interact: on large respecs the step-by-step search often stays ahead, and the tool then returns its plan. Both leave weapon set passives and the ascendancy alone in exact mode (`pob_weapon_sets` plans weapon sets, greedily).
- `pob_leveling` ranks passives with the final gear, gems and level: it gives an order, not the damage you will have while leveling. Weapon set passives are left out.
- `pob_suggest_gems` assumes a free support socket when adding, and does not know which gems you own.
- Uniques are tested with average rolls of their current version. `pob_rank_mods` adds one affix at a time to the item; `pob_craft_item` respects tiers, item level and the 3+3 limit, but not every special crafting rule.
- No prices: PoB Verdict never queries the trade site, so it says what to look for, not what it costs. The trade links are for the current challenge league until you name yours; it is then remembered.
- PoB 0.27 moved the quest rewards from its Configuration tab to the passive tree, and counts none of them for a build saved before: opened there, it shows lower resistances, Life and Spirit. PoB Verdict puts back what the build counted and says so; in your PoB's window, click them on the tree or import the character again.
- PoB gives nothing for clear speed, recovery on kill, leech as survival or freezing as a defence. A worth of 0 there is not a verdict.
- Charms: PoB counts an active charm as always on; in game it lasts a few seconds after its trigger. `pob_summary` says what each one adds. Bloodlines are not in PoB's data yet, so nothing can compute them.
- For skills the game shows as average damage (Flameblast…), `CombinedDPS` is per second here, where PoB's window shows one average hit. PoB also counts a channelled release once per cast of the channel: the numbers here count one per release, and the summary says so.
- PoB computes one part of a skill at a time (the arrow or the explosion of Gas Arrow), at the number of stages set in PoB. `pob_summary` says when another part or more stages change the damage: choose the one you want to compare.
- Sites that export builds can lose skills, supports or weapons their PoB does not know yet. `pob_summary` and `pob_meta` say when a main skill is missing: add it back before reading the DPS.
- With a snapshot, `pob_meta` reads percentages per element, not combinations, and poe.ninja's "All skills" counts gems anywhere on the character, not in the main skill's group.
- `pob_orb_value` models the plain orbs and the omens named above: not essences, desecration, fractured crafting or other omens. Middle tiers are interpolated between the lowest and the best one measured.
- An item text is tested exactly as written. Unlike a paste in PoB, it does not take the anoint or runes of the item it replaces.
- DPS depends on PoB's config (enemy, charges, buffs, custom modifiers). `pob_config changed_only` shows what the build assumes; every comparison tool accepts a `config` to test under the same conditions.

</details>

## Troubleshooting

- **"Path of Building (PoE2) is not installed on this PC"**: install it from [its latest release](https://github.com/PathOfBuildingCommunity/PathOfBuilding-PoE2/releases/latest) and ask again. For a portable PoB, give its folder: *"my PoB is in D:\PoB"*.
- **Your PoB does not know a new item or skill**: ask *"is my PoB up to date?"*. If it is, PoB has not released it yet: tick *Opt-in to weekly beta test builds* in PoB's Options to get it sooner (a new one every Tuesday), or ask for `pob_update` with channel `dev`.
- **Compatibility warning in `pob_status`**: a new PoB version changed something PoB Verdict uses. [Update PoB Verdict](#update).
- **An unknown gem, or a skill with far too little damage after a game patch**: ask for `pob_update` with channel `dev`.
- **Numbers differ from my PoB window**: `pob_status` says which PoB was used. Open your PoB and let it update. For a channelled or average-damage skill the difference is on purpose: see [Limitations](#limitations).
- **Anything wrong with the install**: run [the install command](#install) again. It repairs what is there, starts PoB Verdict, and says what is missing.
- **Tools don't appear**: open a new conversation. Still nothing: run the install command again, and read its lines.

## How it works

<details>
<summary><b>Under the hood</b></summary>

PoB Verdict is a local [MCP](https://modelcontextprotocol.io) server. It gives Claude Code, Codex, Claude Desktop, or any other MCP client, Path of Building (PoE2): 33 tools to read a build, explain any number, say what each piece is worth, rate your gear, compare items, rank uniques, affixes, anoints, runes, jewel sockets and support gems, value an orb on an item, plan weapon set passives, respec or repair the tree, plan the leveling, compare with the best players of your class, and quote PoE2's rules from PoB's game data. A build saved in Path of Building is read again each time you save it. In Claude Code and Codex it also brings a `min-max` skill: read the build and its assumptions first, agree on the goal and constraints, try the cheapest levers first, verify the final combination in one simulation.

- `src/server.mjs` is the MCP server (stdio). It starts `src/engine-worker.mjs` in a separate process.
- `install.ps1` installs the release and checks it. `src/launch.cmd`, the plugins' entry point, finds a Node.js or gets one (`src/launch.ps1`, which also answers the client with the reason when nothing can start), then runs `src/start.mjs`, which installs the npm packages when they are missing (a plugin taken from git). `src/pob-source.mjs` chooses the PoB to run and keeps the copies.
- The worker loads PoB's own `lua51.dll` (LuaJIT) through [koffi](https://koffi.dev), runs PoB's `HeadlessWrapper.lua`, then the bridge (`src/lua/bridge/`, files run as one chunk).
- PoB's console output never reaches the MCP channel. A crash or a hang only restarts the worker, which reloads the current build.
- Comparisons use PoB's own calculator, the one behind its item and passive tooltips. `pob_explain` reads the breakdowns of PoB's Calcs tab.
- The exact respec measures each passive's value in PoB, solves the tree as a connected-tree integer program with [HiGHS](https://highs.dev) (WebAssembly, `src/tree-ilp.mjs`), then checks the plan in PoB, which drops any passive it cannot connect.
- Results are compact JSON, also sent as MCP `structuredContent`. The server sends short instructions to the client, and every tool declares MCP annotations (read-only or not, network or not).
- The plugin is the repository itself: `.claude-plugin/` for Claude Code, `.codex-plugin/` and `.agents/plugins/marketplace.json` for Codex, and `skills/min-max/SKILL.md` (the method).
- The Claude Desktop extension is built by `scripts/build-mcpb.mjs` from `manifest.json` ([MCP Bundle](https://github.com/anthropics/mcpb) format) and attached to each release. `server.json` is the entry in the [MCP Registry](https://registry.modelcontextprotocol.io), published from each release by `.github/workflows/mcp-registry.yml`.

</details>

## Development

<details>
<summary><b>Tests, builds and evals</b></summary>

```powershell
npm install
npm test                                    # end-to-end tests through a real MCP client, against your PoB
$env:POB_MCP_TEST_CODES="a.txt;b.txt"; npm test   # add real builds (files holding a PoB code)
npm run canary                              # run the suite against the newest PoB release
node scripts/build-mcpb.mjs                 # build dist/pob-verdict-<version>.mcpb (Claude Desktop extension)
node scripts/pob-canary.mjs --ref dev       # ... or against PoB's dev branch
```

`pob-compat.json` lists the PoB versions the suite has passed on.

`evals/` holds min-max tasks for an AI assistant (support gem, weapon choice under resistance caps, real boss DPS, crit, defensive respec, combined plan), on a fixed level 90 build, with answers computed by Path of Building. Run them with the real server:

```powershell
claude plugin eval . --mocks off --allow-tools "mcp__plugin_pob-verdict_pob__*" --trust-plugin --no-publish
node evals/pob-cli.mjs pob_suggest_gems '{"limit":5}'   # call one tool from the shell on the eval build
node evals/pob-cli.mjs batch '[{"tool":"pob_optimize_tree","args":{"extra_points":5}},{"tool":"pob_what_if","args":{"scenarios":[{"tree_plan":1}]}}]'   # add --json for one JSON array
```

`pob-cli.mjs` also lets an agent without MCP access solve the tasks from a shell. Each release so far came from agents doing exactly that and listing what slowed them down or misled them.

</details>

Issues and pull requests are welcome: see [CONTRIBUTING.md](CONTRIBUTING.md). A wrong number is the most useful thing you can report.

## Credits and license

MIT © Swih. See [LICENSE](LICENSE).

Built on [Path of Building Community (PoE2)](https://github.com/PathOfBuildingCommunity/PathOfBuilding-PoE2) (MIT). `pob-shim/` contains two of its headless files, unmodified, with its license. The exact respec uses the [HiGHS](https://highs.dev) solver through the `highs` npm package (MIT).

The banner is fan art made with Gemini. The Hammer of Faith, Mageblood, Headhunter and Kalandra's Touch are items of Path of Exile 2, designed by Grinding Gear Games. The item images in the two demos are the game's own, © Grinding Gear Games, taken from the [PoE2 wiki](https://www.poe2wiki.net).

PoB Verdict is a fan project. It is not affiliated with or endorsed by Path of Building Community or Grinding Gear Games. Path of Exile is a trademark of Grinding Gear Games.
