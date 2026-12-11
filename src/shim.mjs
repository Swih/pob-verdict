// The two headless files PoB's installer does not ship (HeadlessWrapper.lua, _SimpleGraphic.def.lua) must match
// the installed PoB version exactly, so we fetch them from PoB's own GitHub tag for that version once and cache them.
// Falls back to the copy bundled with this package when offline. Only GitHub is contacted, never pathofexile.com.
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { SHIM_DIR, enabled } from "./locate.mjs";

const FILES = ["HeadlessWrapper.lua", "_SimpleGraphic.def.lua"];
const RAW = "https://raw.githubusercontent.com/PathOfBuildingCommunity/PathOfBuilding-PoE2";

export function cacheRoot() {
  const base = process.env.LOCALAPPDATA || path.join(os.homedir(), "AppData", "Local");
  return path.join(base, "pob-verdict", "shim");
}

const looksRight = (name, text) =>
  name === "HeadlessWrapper.lua" ? /dofile\("Launch\.lua"\)/.test(text) : /function ConPrintf/.test(text);

export async function resolveShim(pob) {
  if (pob.layout === "checkout") return { dir: pob.src, source: "checkout" };
  const version = pob.version && /^\d+(\.\d+)+$/.test(pob.version) ? pob.version : null;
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
    const res = await fetch(`${RAW}/v${version}/src/${f}`, { signal: AbortSignal.timeout(10_000) });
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
