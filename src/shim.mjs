// The two headless files PoB's installer does not ship (HeadlessWrapper.lua, _SimpleGraphic.def.lua) must match
// the installed PoB version exactly, so we fetch them from PoB's own GitHub tag for that version once and cache them.
// Falls back to the copy bundled with this package when offline. Only GitHub is contacted, never pathofexile.com.
import fs from "node:fs";
import path from "node:path";
import { SHIM_DIR, dataRoot, enabled } from "./locate.mjs";

const FILES = ["HeadlessWrapper.lua", "_SimpleGraphic.def.lua"];
const RAW = "https://raw.githubusercontent.com/PathOfBuildingCommunity/PathOfBuilding-PoE2";

export const cacheRoot = () => path.join(dataRoot(), "shim");

const looksRight = (name, text) =>
  name === "HeadlessWrapper.lua" ? /dofile\("Launch\.lua"\)/.test(text) : /function ConPrintf/.test(text);

export async function resolveShim(pob) {
  if (pob.layout !== "installed") return { dir: pob.src, source: pob.layout };
  // The weekly beta names its commit: "0.25.0-9a094f808"
  const [, release, commit] = /^(\d+(?:\.\d+)+)(?:-([0-9a-f]{7,40}))?$/.exec(pob.version ?? "") ?? [];
  const version = release ? pob.version : null, ref = commit ?? `v${release}`;
  if (!version) return { dir: SHIM_DIR, source: "bundled", note: "PoB version unknown" };
  const dir = path.join(cacheRoot(), "v" + version);
  const wrapperPath = path.join(dir, FILES[0]);
  // Older PoB versions keep every stub inside HeadlessWrapper.lua; newer ones split them into _SimpleGraphic.def.lua
  const needsDef = (text) => text.includes(FILES[1]);
  if (fs.existsSync(wrapperPath) && (!needsDef(fs.readFileSync(wrapperPath, "utf8")) || fs.existsSync(path.join(dir, FILES[1])))) {
    return { dir, source: "cache", version };
  }
  if (enabled("POB_MCP_OFFLINE")) return { dir: SHIM_DIR, source: "bundled", note: "offline mode" };
  const get = async (f) => {
    const res = await fetch(`${RAW}/${ref}/src/${f}`, { signal: AbortSignal.timeout(10_000) });
    if (!res.ok) throw new Error(`${f}: HTTP ${res.status}`);
    const text = await res.text();
    if (!looksRight(f, text)) throw new Error(`${f}: unexpected content`);
    return text;
  };
  try {
    const wrapper = await get(FILES[0]);
    const def = needsDef(wrapper) ? await get(FILES[1]) : null;
    fs.mkdirSync(dir, { recursive: true });
    if (def) fs.writeFileSync(path.join(dir, FILES[1]), def, "utf8");
    fs.writeFileSync(wrapperPath, wrapper, "utf8"); // written last: its presence marks a complete cache entry
    return { dir, source: "downloaded", version };
  } catch (e) {
    return { dir: SHIM_DIR, source: "bundled", note: `could not fetch files for v${version}: ${e.message}` };
  }
}
