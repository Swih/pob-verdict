// The text of a trade results page, as the browser copies it, and Ctrl+C items (made-up listings)
import test from "node:test";
import assert from "node:assert/strict";
import { parseListings } from "../src/listings.mjs";

export const PAGE = `Path of Exile 2 Trade
Search Listed Items
Showing 3 results (12 matched)
Storm Bite
Grand Maul
Two Hand Mace
Quality: +20%
Physical Damage: 210-350
Critical Hit Chance: 5.00%
Attacks per Second: 1.10
Item Level: 81
Requires: Level 65, 150 Str
40% increased Physical Damage
Bonded: 40% increased effect of Fully Broken Armour
Adds 20 to 35 Physical Damage
120% increased Physical Damage
+38% to Critical Damage Bonus
Sum: 44.53
~b/o 9 divine
DPS 308.0 Physical DPS 308.0
Asking Price: 9×Fee:  21 877
Item is in demand
listed 55 minutes ago
Acc: [Somebody#1234](https://example.org/profile)
Dusk Loop
Ruby Ring
Ring
Quality (Attack Modifiers): +20%
Item Level: 79
Requires: Level 60
+30% to Fire Resistance
+90 to maximum Life
+21% to Cold Resistance
+51% total Elemental Resistance
~price 1/2 divine
Corrupted
Acc: Other#1
Heart of the Well
Diamond
Jewel
Item Level: 82
Gain 11% of Damage as Extra Fire Damage
4% increased Cooldown Recovery Rate
Countless souls scream in agonising harmony, forever sinking under the weight of the newly dead.
~b/o 30 exalted
Acc: Third#2
`;

test("listings: a copied page gives each item, without its runes, totals, seller or flavour marks", () => {
  const r = parseListings(PAGE);
  assert.equal(r.length, 3);
  const [mace, ring, jewel] = r;
  assert.equal(mace.name, "Storm Bite"); assert.equal(mace.base, "Grand Maul"); assert.equal(mace.item_level, 81); assert.equal(mace.required_level, 65);
  assert.deepEqual(mace.runes, ["40% increased Physical Damage", "Bonded: 40% increased effect of Fully Broken Armour"]);
  assert.deepEqual(mace.lines, ["Adds 20 to 35 Physical Damage", "120% increased Physical Damage", "+38% to Critical Damage Bonus"]);
  assert.deepEqual(mace.price, { amount: 9, currency: "divine" });
  assert.equal(mace.in_demand, true); assert.equal(mace.site_sum, 44.53); assert.equal(mace.corrupted, undefined);
  assert.deepEqual(ring.lines, ["+30% to Fire Resistance", "+90 to maximum Life", "+21% to Cold Resistance"]);
  assert.equal(ring.corrupted, true); assert.equal(ring.price.amount, 0.5); assert.equal(ring.runes, undefined);
  assert.equal(jewel.base, "Diamond"); assert.equal(jewel.price.currency, "exalted");
  assert.ok(!JSON.stringify(r).includes("#1234") && !JSON.stringify(r).includes("Somebody"), "no seller");
});

test("listings: several Ctrl+C items in a row", () => {
  const item = (n, price) => `Item Class: Rings\nRarity: Rare\n${n}\nRuby Ring\n--------\nItem Level: 80\n--------\n+30% to Fire Resistance (implicit)\n--------\n+80 to maximum Life\n${price ? `--------\nNote: ~b/o ${price}\n` : ""}`;
  const r = parseListings(item("One Loop", "20 divine") + "\n" + item("Two Loop"));
  assert.equal(r.length, 2);
  assert.deepEqual(r[0].price, { amount: 20, currency: "divine" });
  assert.ok(!r[0].item_text.includes("Note:") && r[0].item_text.includes("+80 to maximum Life"));
  assert.equal(r[1].price, null);
});

test("listings: any other text gives none", () => {
  assert.deepEqual(parseListings("hello, nothing here\nItem Level: high"), []);
  assert.deepEqual(parseListings(""), []);
});
