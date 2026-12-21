# Passives, supports, mana

## Passives

- `pob_suggest_nodes`: gain per point for the whole path; `target_gain` is the named node alone.
- `pob_optimize_tree`: `remove_points` to move points, `extra_points` to spend new ones, `allocate` for a node the player wants, `avoid`, `equip` and `gems` to plan around a purchase. Defences do not drop unless `defence_tolerance_pct` allows it.
- `repair: true` when a constraint is broken now: the cheapest fix; `out_of_reach` is left to gear.
- `safe_plan` comes when the gain rests on an enemy state of the config: propose it first.
- `method: "exact"` gives a second opinion on a big respec.
- Keystones stay unless `allow_keystone_removal`: PoB often values them at 0. Read `keystones_taken`.
- Quest rewards sit on PoB's tree since 0.27 and cost no point.
- Weapon set points are free: `pob_weapon_sets` plans them.

## Supports

- `pob_suggest_gems`: `needs` says what a support depends on, `limited_use` that PoB counts it as if used nonstop, `needs_kills` that it does nothing on a lone boss.
- `measured_little` is often a support kept for clear or comfort: `what_it_does` says what for. Ask before replacing it.
- `twin_groups` are changed together (`also_groups`).

## Mana

`ManaNetPerSecond` below 0: the skill cannot be used nonstop. To make it affordable, use it as the objective of `pob_optimize_tree` or `pob_suggest_nodes`, as the metric of `pob_suggest_gems`, or as `constraints.min`. The main skill must be the one that deals the damage.

## Attributes

A violation on Str, Dex or Int means an item or a gem the character can no longer use. `switch_attributes` changes an attribute node's choice for free.
