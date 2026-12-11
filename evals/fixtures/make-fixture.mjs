import fs from "node:fs";
// Rebuilds the eval fixture (a level 90 Fireball Sorceress) with the installed PoB: node evals/fixtures/make-fixture.mjs
import path from "node:path";
import { fileURLToPath } from "node:url";
import { Engine } from "../../src/engine.mjs";
import { encodeCode } from "../../src/codes.mjs";
const OUT = path.dirname(fileURLToPath(import.meta.url));
const e = new Engine({ log: () => {} }); await e.start();
await e.call("new_build", { class: "Sorceress", level: 90, name: "Fireball Sorceress (eval fixture)" });
await e.call("apply", { add_skill: "Fireball 20/0  1\nFire Penetration I 1/0  1\nMagnified Area I 1/0  1", main_skill: 1 });
const R = (name, base, ...mods) => ({ item_text: ["Rarity: RARE", name, base, ...mods].join("\n") });
const gear = [
  { ...R("Doom Song", "Withered Wand", "40% increased Spell Damage", "18% increased Cast Speed", "+2 to Level of all Fire Spell Skills"), slot: "Weapon 1" },
  { ...R("Grim Ward", "Twig Focus", "+60 to maximum Energy Shield", "+38% to Cold Resistance", "30% increased Spell Damage"), slot: "Weapon 2" },
  { ...R("Dusk Shroud", "Silk Robe", "+120 to maximum Energy Shield", "+70 to maximum Life", "+35% to Fire Resistance", "+32% to Lightning Resistance") },
  { ...R("Hate Crown", "Twig Circlet", "+60 to maximum Energy Shield", "+60 to maximum Life", "+30% to Cold Resistance", "+20% to Lightning Resistance", "+30 to Intelligence") },
  { ...R("Rift Grip", "Torn Gloves", "+50 to maximum Life", "+36% to Lightning Resistance", "+20% to Cold Resistance") },
  { ...R("Pyre Tread", "Rough Greaves", "+60 to maximum Life", "25% increased Movement Speed", "+34% to Fire Resistance") },
  { ...R("Storm Loop", "Sapphire Ring", "+40 to maximum Life", "+30% to Lightning Resistance", "+20% to Cold Resistance"), slot: "Ring 1" },
  { ...R("Ember Loop", "Ruby Ring", "+45 to maximum Life", "+30% to Fire Resistance", "+10% to Cold Resistance"), slot: "Ring 2" },
  { ...R("Sun Charm", "Gold Amulet", "+60 to maximum Life", "+1 to Level of all Spell Skills", "+40 to Intelligence") },
];
await e.call("apply", { equip: gear });
for (const n of [40, 40, 20]) {
  const p = await e.call("optimize_tree", { extra_points: n, objective: "CombinedDPS", attribute: "int" });
  await e.call("apply", { tree_plan: p.plan_id });
}
await e.call("apply", { config: { usePowerCharges: true, conditionEnemyShocked: true } });
const { xml } = await e.call("export");
fs.writeFileSync(path.join(OUT, "fireball-sorceress.txt"), encodeCode(xml) + "\n");
e.close();
