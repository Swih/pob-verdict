// A group of builds the player gives (PoB codes or links): what each one uses, counted across the group, in the
// shape pob_meta reads from a poe.ninja snapshot. Passives travel as node ids; the bridge names them from the tree.
const ENTITIES = { amp: "&", lt: "<", gt: ">", quot: '"', apos: "'" };
const unescape = (s) => s.replace(/&(amp|lt|gt|quot|apos|#\d+|#x[0-9a-f]+);/gi, (m, e) =>
  e[0] === "#" ? String.fromCodePoint(e[1] === "x" || e[1] === "X" ? parseInt(e.slice(2), 16) : Number(e.slice(1))) : ENTITIES[e.toLowerCase()]);
const attrs = (tag) => {
  const out = {};
  for (const m of tag.matchAll(/(\w+)="([^"]*)"/g)) out[m[1]] = unescape(m[2]);
  return out;
};
// The element's own block when sets of it exist (active skill set, item set, tree spec), else the whole section
function active(section, setTag, activeId, byIndex) {
  const sets = [...section.matchAll(new RegExp(`<${setTag}\\b([^>]*)>([\\s\\S]*?)</${setTag}>`, "g"))];
  if (!sets.length) return section;
  if (byIndex) return (sets[(Number(activeId) || 1) - 1] ?? sets[0])[2];
  return (sets.find((s) => attrs(s[1]).id === String(activeId)) ?? sets[0])[2];
}

// The affixes of a rare or magic item: "slot|line with # for its numbers" -> the best value worn in that slot
function readAffixes(into, slotName, lines) {
  if (!/^Rarity: (RARE|MAGIC)/i.test(lines[0] ?? "") || /Swap$|^Flask|^Charm|Set \d$/.test(slotName ?? "")) return;
  const slot = (slotName ?? "Jewel").replace(/ \d+$/, "");
  const at = lines.findIndex((l) => /^Implicits: \d+$/.test(l));
  for (const raw of at < 0 ? [] : lines.slice(at + 1)) {
    const l = raw.replace(/^(?:\{[^}]*\})+/, ""); // {rune}, {crafted}…
    if (l.startsWith("<") || /^(Bonded:|Allocates )/.test(l)) continue;
    const value = Number(l.match(/\d+(?:\.\d+)?/)?.[0] ?? 1);
    const key = slot + "|" + l.replace(/\d+(?:\.\d+)?/g, "#");
    into.set(key, Math.max(into.get(key) ?? 0, value));
  }
}

// What the group's rares have in common: affixes on at least half of the builds, next to the player's own value
export function commonAffixes(mine, builds, limit = 14) {
  const rows = [];
  for (const key of new Set(builds.flatMap((b) => [...b.affixes.keys()]))) {
    const values = builds.map((b) => b.affixes.get(key)).filter((v) => v !== undefined).sort((x, y) => y - x);
    if (values.length < 2 || values.length < builds.length / 2) continue;
    const [slot, line] = key.split("|");
    const yours = mine.affixes.get(key) ?? null, median = values[Math.floor(values.length / 2)];
    if (yours !== null && yours >= median * 0.8) continue;
    rows.push({ slot, affix: line, builds: values.length, their_values: values, yours });
  }
  return rows.sort((x, y) => y.builds - x.builds || (x.yours === null ? 0 : 1) - (y.yours === null ? 0 : 1)).slice(0, limit);
}

// The player's statistics page for this class and main skill: a link they open themselves, never fetched
export function buildsPageLink({ league, className, skill }) {
  const slug = String(league ?? "").toLowerCase().replace(/[^a-z0-9]/g, "");
  if (!slug) return "https://poe.ninja/poe2/builds";
  const q = new URLSearchParams();
  if (className) q.set("class", className);
  if (skill) q.set("skills", skill);
  return `https://poe.ninja/poe2/builds/${slug}${q.size ? "?" + q : ""}`;
}

export function readBuild(xml) {
  const build = attrs(xml.match(/<Build\b[^>]*>/)?.[0] ?? "");
  // Skills: enabled groups of the active skill set
  const skillsSec = xml.match(/<Skills\b([^>]*)>([\s\S]*?)<\/Skills>/);
  const skillsBlock = skillsSec ? active(skillsSec[2], "SkillSet", attrs(skillsSec[1]).activeSkillSet) : "";
  // Self-closing groups count too: mainSocketGroup is an index
  const groups = [...skillsBlock.matchAll(/<Skill\b([^>]*?)\/>|<Skill\b([^>]*)>([\s\S]*?)<\/Skill>/g)].map((m) => [m[0], m[1] ?? m[2], m[3] ?? ""]);
  // Gems by their game id: nameSpec keeps the name of when the build was saved (Martial Tempo, now Rapid Attacks I)
  const gems = new Map(), skillGroups = [];
  let main;
  groups.forEach((g, i) => {
    if (attrs(g[1]).enabled === "false") return;
    const list = [...g[2].matchAll(/<Gem\b[^>]*>/g)].map((m) => attrs(m[0])).filter((a) => a.enabled !== "false" && (a.nameSpec || a.skillId))
      .map((a) => ({ name: a.nameSpec || a.skillId, skill_id: a.skillId || undefined, gem_id: a.gemId || undefined }));
    list.forEach((x) => gems.set(x.gem_id ?? x.skill_id ?? x.name, x));
    if (list.length) skillGroups.push(list);
    if (i + 1 === Number(build.mainSocketGroup)) main = list[0];
  });
  // Items: the active item set's slots, and the jewels in the active tree's sockets
  const itemsSec = xml.match(/<Items\b([^>]*)>([\s\S]*?)<\/Items>/);
  const items = new Map();
  for (const m of (itemsSec?.[2] ?? "").matchAll(/<Item\b([^>]*)>([\s\S]*?)<\/Item>/g)) items.set(attrs(m[1]).id, unescape(m[2]));
  const setBlock = itemsSec ? active(itemsSec[2], "ItemSet", attrs(itemsSec[1]).activeItemSet) : "";
  const worn = [...setBlock.matchAll(/<Slot\b[^>]*>/g)].map((m) => attrs(m[0])).filter((s) => s.itemId && s.itemId !== "0");
  const treeSec = xml.match(/<Tree\b([^>]*)>([\s\S]*?)<\/Tree>/);
  const specs = [...(treeSec?.[2] ?? "").matchAll(/<Spec\b([^>]*?)\/>|<Spec\b([^>]*)>([\s\S]*?)<\/Spec>/g)];
  const spec = specs[(Number(attrs(treeSec?.[1] ?? "").activeSpec) || 1) - 1] ?? specs[0];
  const specAttrs = attrs(spec?.[1] ?? spec?.[2] ?? "");
  const jewels = [...(spec?.[3] ?? "").matchAll(/<Socket\b[^>]*>/g)].map((m) => attrs(m[0])).filter((s) => s.itemId && s.itemId !== "0");
  const uniques = new Set(), anoints = new Set(), affixes = new Map();
  for (const s of [...worn, ...jewels]) {
    const text = items.get(s.itemId);
    if (!text) continue;
    const lines = text.split(/\r?\n/).map((l) => l.trim().replace(/^\{[^}]*\}/, "").trim()).filter(Boolean);
    if (/^Rarity: UNIQUE/i.test(lines[0] ?? "") && lines[1]) uniques.add(lines[1]);
    readAffixes(affixes, s.name, lines);
    if (s.name === "Amulet") for (const l of lines) { const a = l.match(/^Allocates (.+)$/); if (a) anoints.add(a[1]); }
  }
  const nodes = (specAttrs.nodes ?? "").split(",").map(Number).filter((n) => Number.isInteger(n) && n > 0);
  return { className: build.className, ascendancy: build.ascendClassName, level: Number(build.level) || undefined, main, gems: [...gems.values()], skill_groups: skillGroups, affixes, uniques: [...uniques], anoints: [...anoints], nodes };
}

// The same build with its gems as PoB reads them ([{ main, gems: [{ name, gem_id }] }]): ids change between versions
export function withPobGems(read, skills) {
  if (!skills?.length) return read;
  const gems = new Map();
  for (const s of skills) for (const g of s.gems) gems.set(g.gem_id ?? g.name, g);
  return { ...read, gems: [...gems.values()], skill_groups: skills.map((s) => s.gems), main: skills.find((s) => s.main)?.gems[0] };
}

// Counted across the group: entries (section, name, pct), passive node counts, and who the builds are
export function groupEntries(builds) {
  const n = builds.length;
  const count = new Map(), nodeCounts = {};
  const ids = new Map();
  const add = (section, name, skillId, gemId) => {
    const k = section + "|" + (gemId ?? skillId ?? name);
    if (!ids.has(k)) ids.set(k, { section, name, skill_id: skillId, gem_id: gemId });
    count.set(k, (count.get(k) ?? 0) + 1);
  };
  for (const b of builds) {
    if (b.main) add("main_skills", b.main.name, b.main.skill_id, b.main.gem_id);
    b.gems.forEach((g) => add("skills", g.name, g.skill_id, g.gem_id));
    b.uniques.forEach((u) => add("items", u));
    b.anoints.forEach((a) => add("anoints", a));
    for (const id of new Set(b.nodes)) nodeCounts[id] = (nodeCounts[id] ?? 0) + 1;
  }
  const entries = [...count].map(([k, c]) => ({ ...(ids.get(k) ?? { section: k.split("|")[0], name: k.split("|")[1] }), pct: Math.round((c / n) * 1000) / 10 }));
  const who = {};
  for (const b of builds) { const k = [b.className, b.ascendancy].filter(Boolean).join(" / ") || "unknown"; who[k] = (who[k] ?? 0) + 1; }
  return { entries, node_counts: nodeCounts, population: n, classes: who, skill_groups: builds.map((b) => b.skill_groups) };
}
