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

export function readBuild(xml) {
  const build = attrs(xml.match(/<Build\b[^>]*>/)?.[0] ?? "");
  // Skills: enabled groups of the active skill set
  const skillsSec = xml.match(/<Skills\b([^>]*)>([\s\S]*?)<\/Skills>/);
  const skillsBlock = skillsSec ? active(skillsSec[2], "SkillSet", attrs(skillsSec[1]).activeSkillSet) : "";
  // Self-closing groups count too: mainSocketGroup is an index
  const groups = [...skillsBlock.matchAll(/<Skill\b([^>]*?)\/>|<Skill\b([^>]*)>([\s\S]*?)<\/Skill>/g)].map((m) => [m[0], m[1] ?? m[2], m[3] ?? ""]);
  // Gems by their game id: nameSpec keeps the name of when the build was saved (Martial Tempo, now Rapid Attacks I)
  const gems = new Map();
  let main;
  groups.forEach((g, i) => {
    if (attrs(g[1]).enabled === "false") return;
    const list = [...g[2].matchAll(/<Gem\b[^>]*>/g)].map((m) => attrs(m[0])).filter((a) => a.enabled !== "false" && (a.nameSpec || a.skillId))
      .map((a) => ({ name: a.nameSpec || a.skillId, skill_id: a.skillId || undefined, gem_id: a.gemId || undefined }));
    list.forEach((x) => gems.set(x.gem_id ?? x.skill_id ?? x.name, x));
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
  const uniques = new Set(), anoints = new Set();
  for (const s of [...worn, ...jewels]) {
    const text = items.get(s.itemId);
    if (!text) continue;
    const lines = text.split(/\r?\n/).map((l) => l.trim().replace(/^\{[^}]*\}/, "").trim()).filter(Boolean);
    if (/^Rarity: UNIQUE/i.test(lines[0] ?? "") && lines[1]) uniques.add(lines[1]);
    if (s.name === "Amulet") for (const l of lines) { const a = l.match(/^Allocates (.+)$/); if (a) anoints.add(a[1]); }
  }
  const nodes = (specAttrs.nodes ?? "").split(",").map(Number).filter((n) => Number.isInteger(n) && n > 0);
  return { className: build.className, ascendancy: build.ascendClassName, level: Number(build.level) || undefined, main, gems: [...gems.values()], uniques: [...uniques], anoints: [...anoints], nodes };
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
  return { entries, node_counts: nodeCounts, population: n, classes: who };
}
