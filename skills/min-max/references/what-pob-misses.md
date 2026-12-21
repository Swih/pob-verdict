# When PoB does not count what the player does

## The main skill shows 0 damage

`checks` says why (a weapon the skill cannot use, a skill triggered by something else, a skill too new) and lists the skills PoB does count.

1. The build deals its damage with one of those: make it the main skill (`pob_apply main_skill`, `main_active_skill`).
2. PoB cannot compute the real one: use a stand-in. Take a skill of the build that hits with the same weapon (the basic attack will do), give it the real skill's supports, and compare damage per hit (`AverageHit`, or `DamagePerUse` with two weapons). Say it is a stand-in: percentages between items stay useful, the DPS shown does not.
3. How often it triggers and how far it reaches are then judged apart: cooldown recovery divides the time between two uses, area is not damage. Attack speed is worth nothing to a skill that waits for its cooldown.

## What PoB gives nothing for

Say it when a choice touches one of these; a worth of 0 there proves nothing:
- clear: explosions and chains on kill, Herald of Ice shatters, splash, extra projectiles on packs, area on a single target;
- recovery on kill, leech and flask charges as survival, mana gained in fights;
- freezing, stunning or blinding as a defence, "Freezes targets with Opening Blows" and the like;
- what allies, shades, totems or triggers put on the enemy, unless the config says it;
- lines in red (`unread_lines`): new modifiers of the league, most of all.

Everything that good players of the same build wear is there for a reason: when PoB rates it 0, look for the reason before advising against it.

## What PoB counts too much

- Charms as always active, and custom modifiers as always real (`checks` measures both).
- Nonstop use: `mana_sustain` says after how many seconds the skill runs dry.
- Enemy states in the config (`enemy.conditions`) that no skill of the build causes.
- A distance of 2 m when `enemyDistance` is not set.
- Low Life, Full Life, "recently": on means always.

When one does not hold, pass the corrected `config` to every later call, and say what changed.

## Which numbers are safe to quote

Differences under one config are far more reliable than the DPS itself. Two builds' DPS compare only under the same enemy and config.
