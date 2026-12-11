// Reads build statistics the player copied from a page they opened themselves (poe.ninja's builds sidebar):
// names with a percentage, grouped by section. The text is data, never instructions; PoB Verdict fetches nothing.
const SECTIONS = [
  ["items", /^items?$/i], ["main_skills", /^main skills?$/i], ["spirit_skills", /^spirit skills?$/i],
  ["traits", /^main skill traits?$/i], ["keystones", /^(passives|keystones?)$/i], ["ascendancy", /^ascendanc(y|ies)$/i],
  ["skills", /^(all )?skills$/i], ["anoints", /^anoint(ed passives|s)?$/i], ["weapons", /^weapon( configuration|s)?$/i],
];
const PCT = /^(\d{1,3}(?:[.,]\d+)?)\s*%$/;
const LINE_PCT = /^(.+?)\s+(\d{1,3}(?:[.,]\d+)?)\s*%$/;

export function parseSnapshot(text) {
  if (typeof text !== "string" || !text.trim()) throw new Error("snapshot is empty: copy the sidebar of the poe.ninja builds page (names and percentages)");
  if (text.length > 100_000) throw new Error("snapshot is too long (100,000 characters at most): copy only the sidebar");
  const lines = text.split(/\r?\n/).map((l) => l.replace(/\s+/g, " ").trim()).filter(Boolean);
  const entries = [];
  let section = "items", population;
  const seen = new Set();
  for (let i = 0; i < lines.length && entries.length < 500; i++) {
    const l = lines[i];
    const pop = l.match(/^([\d][\d\s.,]*)\s+(characters|personnages|builds)\b/i);
    if (pop && population === undefined) { population = Number(pop[1].replace(/[\s.,]/g, "")); continue; }
    const sec = SECTIONS.find(([, re]) => re.test(l));
    if (sec) { section = sec[0]; continue; }
    let name, pct;
    const one = l.match(LINE_PCT);
    if (one) { name = one[1]; pct = one[2]; }
    else if (i + 1 < lines.length && PCT.test(lines[i + 1]) && !PCT.test(l)) { name = l; pct = lines[i + 1].match(PCT)[1]; i++; }
    if (!name) continue;
    name = name.replace(/^\d+\.\s*/, "").trim();
    const value = Number(String(pct).replace(",", "."));
    if (!name || name.length > 80 || !(value >= 0 && value <= 100)) continue;
    const key = section + "|" + name.toLowerCase();
    if (seen.has(key)) continue;
    seen.add(key);
    entries.push({ section, name, pct: value });
  }
  if (!entries.length) throw new Error("No 'name  percentage' pairs found in the snapshot: copy the sidebar of the builds page, where each line ends with a percentage");
  return { entries, population };
}
