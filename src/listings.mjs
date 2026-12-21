// Reads listings out of a trade results page the player copied (Ctrl+A, Ctrl+C), or out of several Ctrl+C item texts.
// Text only: nothing here contacts the trade site. Seller accounts are never kept.
const PROPERTY = /^(Quality|(Physical|Elemental|Fire|Cold|Lightning|Chaos) Damage|Critical Hit Chance|Attacks per Second|Reload Time|Block( chance)?|Armour|Evasion( Rating)?|Energy Shield|Runic Ward|Spirit|Charm Slots|Radius|Limited to|Item Level|Requires|Sockets)\b[^:]*:/i;
// Where an item's own lines stop: the site's totals, the price, the damage summary
const END = /^(Sum:|~(b\/o|price)\b|DPS\s*[\d.,]|(Physical|Elemental) DPS|Asking Price|Fee:|listed\b|Fixed Price|Exact Price|Offline|Online)|^[+-]?[\d.,]+%? total\b/i;
const PRICE = /~(?:b\/o|price)\s+([\d.,/]+)\s+([a-z][a-z-]*)/i;
const STATE = /^((Twice )?Corrupted|Mirrored|Sanctified|Unidentified|Unrevealed)$/i;
const number = (s) => { const [a, b] = String(s).replace(/,/g, "").split("/").map(Number); return b ? a / b : a; };

function price(text) {
  const m = text.match(PRICE);
  return m && Number.isFinite(number(m[1])) ? { amount: number(m[1]), currency: m[2].toLowerCase() } : null;
}

// One block of the page: header (name, base, category), properties, then lines. Runes come first, up to the last "Bonded:"
function block(lines) {
  const first = lines.findIndex((l) => PROPERTY.test(l));
  if (first < 1 || !lines.some((l) => /^Item Level:\s*\d/i.test(l))) return null;
  let at = lines.findLastIndex((l, i) => i >= first && i < first + 14 && PROPERTY.test(l));
  const head = lines.slice(Math.max(0, first - 3), first), props = lines.slice(first, at + 1);
  const prop = (name) => props.find((l) => l.toLowerCase().startsWith(name))?.match(/([+-]?[\d.]+)/g)?.at(-1);
  const out = { name: head.length > 2 ? head[0] : undefined, base: head.length > 1 ? head.at(-2) : head[0], item_level: Number(prop("item level")) || undefined, quality: Math.abs(Number(prop("quality"))) || 0 };
  const catalyst = props.find((l) => /^Quality \(/i.test(l));
  if (catalyst) out.quality_line = catalyst;
  const radius = props.find((l) => /^Radius:/i.test(l));
  if (radius) out.radius = radius;
  const level = props.find((l) => /^Requires/i.test(l))?.match(/Level (\d+)/i);
  if (level) out.required_level = Number(level[1]);
  const mods = [];
  let quoted = false;
  for (const l of lines.slice(at + 1)) {
    if (END.test(l)) break;
    if (STATE.test(l)) continue;
    if (/^["“]/.test(l)) quoted = true; // flavour text
    if (!quoted) mods.push(l.replace(/^Grants Skill Level (\d+)/i, "Grants Skill: Level $1"));
    if (/["”][^"”]*$/.test(l)) quoted = false;
  }
  const bonded = mods.findLastIndex((l, i) => i < 14 && /^Bonded:/i.test(l));
  if (bonded >= 0) out.runes = mods.splice(0, bonded + 1);
  out.lines = mods;
  // The states can come after the site's totals
  for (const l of lines) if (STATE.test(l)) out[/corrupted/i.test(l) ? "corrupted" : l.toLowerCase()] = true;
  const rest = lines.join("\n");
  out.price = price(rest);
  if (/in demand/i.test(rest)) out.in_demand = true;
  const sum = rest.match(/^Sum: ([\d.,]+)/m);
  if (sum) out.site_sum = number(sum[1]);
  return out;
}

export function parseListings(text) {
  const clean = String(text ?? "").replace(/\r/g, "").replace(/\[([^\]\n]*)\]\([^)\n]*\)/g, "$1");
  // Ctrl+C texts, one after the other: each is a whole item already
  if (/^Item Class:/m.test(clean) && !/^Showing \d+ results/m.test(clean)) {
    return clean.split(/^(?=Item Class:)/m).filter((t) => /^Item Class:/.test(t)).map((t) => ({ item_text: t.replace(/^Note: .*$/m, "").trim(), price: price(t), corrupted: /^Corrupted$/m.test(t) || undefined }));
  }
  const start = clean.match(/^Showing \d+ results.*$/m);
  const body = start ? clean.slice(start.index + start[0].length) : clean;
  return body.split(/^\s*Acc:.*$/m).map((b) => block(b.split("\n").map((l) => l.trim()).filter(Boolean))).filter(Boolean);
}
