// Finds a Path of Building (PoE2) copy to drive: the player's install by default, or a git checkout.
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";

const here = path.dirname(fileURLToPath(import.meta.url));
export const SHIM_DIR = path.join(here, "..", "pob-shim");

// An environment setting, ignoring empty values and placeholders a client left unfilled ("${user_config.x}").
export function setting(name) {
  const v = process.env[name];
  return v && !v.includes("${") ? v : undefined;
}
export const enabled = (name) => /^(1|true|yes)$/i.test(setting(name) ?? "");

function candidates() {
  const list = [];
  // Absolute: the engine runs from PoB's own folder, where a relative path would point elsewhere
  if (setting("POB_MCP_POB_DIR")) list.push(path.resolve(setting("POB_MCP_POB_DIR")));
  const appdata = process.env.APPDATA || path.join(os.homedir(), "AppData", "Roaming");
  list.push(path.join(appdata, "Path of Building Community (PoE2)"));
  if (process.env.PROGRAMDATA) list.push(path.join(process.env.PROGRAMDATA, "Path of Building Community (PoE2)"));
  return list;
}

// Where PoB Verdict keeps its own files: settings, the headless files, its copies of PoB
export function dataRoot() {
  return setting("POB_MCP_DATA_DIR") ?? path.join(process.env.LOCALAPPDATA || path.join(os.homedir(), "AppData", "Local"), "pob-verdict");
}

export function readVersion(dir) {
  try {
    const xml = fs.readFileSync(path.join(dir, "manifest.xml"), "utf8");
    return /<Version[^>]*\bnumber="([^"]+)"/.exec(xml)?.[1] ?? null;
  } catch { return null; }
}

// A PoB copy in this folder ({ root, layout, runtime, src, shim, version }), or null
export function candidateAt(root) {
  if (fs.existsSync(path.join(root, "src", "HeadlessWrapper.lua")) && fs.existsSync(path.join(root, "runtime", "lua51.dll"))) {
    const src = path.join(root, "src");
    return { root, layout: "checkout", runtime: path.join(root, "runtime"), src, shim: src, version: readVersion(root) };
  }
  if (fs.existsSync(path.join(root, "lua51.dll")) && fs.existsSync(path.join(root, "Launch.lua"))) {
    return { root, layout: "installed", runtime: root, src: root, shim: SHIM_DIR, version: readVersion(root) };
  }
  return null;
}

// The first PoB found, or throws with a helpful message.
export function locatePob() {
  const tried = [];
  for (const root of candidates()) {
    tried.push(root);
    const pob = candidateAt(root);
    if (pob) return pob;
  }
  if (process.platform !== "win32") throw new Error("Path of Building is a Windows program: this server currently supports Windows only.");
  throw new Error(`Path of Building (PoE2) not found. Install it from https://pathofbuilding.community, or set POB_MCP_POB_DIR. Looked in: ${tried.join(" | ")}`);
}

// Where PoB keeps the player's saved builds (used only when the user asks to save).
export function buildsDir() {
  if (setting("POB_MCP_BUILDS_DIR")) return setting("POB_MCP_BUILDS_DIR");
  return path.join(os.homedir(), "Documents", "Path of Building (PoE2)", "Builds");
}
