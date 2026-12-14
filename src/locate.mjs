// Finds the Path of Building (PoE2) to drive: the player's install, or a git checkout.
import { execFileSync } from "node:child_process";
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
export const DOWNLOAD = "https://github.com/PathOfBuildingCommunity/PathOfBuilding-PoE2/releases/latest";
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

// Installed in another folder: the program Windows opens pob2:// links with
export const windows = {
  pobFolder() {
    if (process.platform !== "win32") return null;
    try {
      const out = execFileSync("reg.exe", ["query", "HKCR\\pob2\\shell\\open\\command", "/ve"], { encoding: "utf8", windowsHide: true, timeout: 5_000, stdio: ["ignore", "pipe", "ignore"] });
      const exe = /"([^"]+\.exe)"/i.exec(out)?.[1];
      return exe ? path.dirname(exe) : null;
    } catch { return null; }
  },
  // The player's Documents folder: OneDrive or the player can have moved it
  documents() {
    if (process.platform !== "win32") return null;
    try {
      const out = execFileSync("reg.exe", ["query", "HKCU\\Software\\Microsoft\\Windows\\CurrentVersion\\Explorer\\User Shell Folders", "/v", "Personal"], { encoding: "utf8", windowsHide: true, timeout: 5_000, stdio: ["ignore", "pipe", "ignore"] });
      const dir = /\bREG_(?:EXPAND_)?SZ\s+(.+)/.exec(out)?.[1].trim().replace(/%([^%]+)%/g, (m, n) => process.env[n] ?? m);
      if (!dir || fs.existsSync(dir)) return dir || null;
      // reg.exe answers in the console's old code page, where some folder names are lost: ask Windows through PowerShell
      const exact = execFileSync("powershell.exe", ["-NoProfile", "-Command", "[Console]::OutputEncoding = [Text.Encoding]::UTF8; [Environment]::GetFolderPath('MyDocuments')"], { encoding: "utf8", windowsHide: true, timeout: 10_000, stdio: ["ignore", "pipe", "ignore"] }).trim();
      return exact && fs.existsSync(exact) ? exact : null;
    } catch { return null; }
  },
};
// PoB's program in this folder; null for the PoE1 version of PoB, whose folder looks the same
export function pobExe(root) {
  try { const f = fs.readdirSync(root).find((n) => /^Path of Building.*PoE2.*\.exe$/i.test(n)); return f ? path.join(root, f) : null; } catch { return null; }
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

// The first PoB found, or throws with what to tell the player. folder: where the player said it is
export function locatePob(folder) {
  for (const root of [...(folder ? [folder] : []), ...candidates()]) {
    const pob = candidateAt(root);
    if (pob) return pob;
  }
  const elsewhere = windows.pobFolder();
  if (elsewhere && pobExe(elsewhere) && candidateAt(elsewhere)) return candidateAt(elsewhere);
  if (process.platform !== "win32") throw new Error("Path of Building is a Windows program: this server currently supports Windows only.");
  throw new Error(`Path of Building (PoE2) is not installed on this PC, and PoB Verdict computes nothing without it. Tell the player first: download PathOfBuildingCommunity-PoE2-Setup.exe from ${DOWNLOAD}, install it, then say so here (nothing else to set up). If it is already on the PC (a portable version), call pob_update with its folder.`);
}

// Where PoB keeps the player's saved builds. pobRoot: the folder of the player's own PoB
export function buildsDir(pobRoot) {
  if (setting("POB_MCP_BUILDS_DIR")) return setting("POB_MCP_BUILDS_DIR");
  // A portable PoB keeps the player's files in its own folder, an installed one (installed.cfg) in Windows' Documents
  const portable = pobRoot && fs.existsSync(path.join(pobRoot, "Launch.lua")) && !fs.existsSync(path.join(pobRoot, "installed.cfg"));
  const user = portable ? pobRoot : path.join(windows.documents() ?? path.join(os.homedir(), "Documents"), "Path of Building (PoE2)");
  // "Build save path" in PoB's options. Only this attribute is read from the file.
  let chosen;
  try { chosen = /\bbuildPath="([^"]+)"/.exec(fs.readFileSync(path.join(user, "Settings.xml"), "utf8"))?.[1]; } catch {}
  if (chosen) {
    const plain = { amp: "&", quot: '"', apos: "'", "#39": "'", lt: "<", gt: ">" };
    chosen = path.resolve(pobRoot ?? user, chosen.replace(/&(amp|quot|apos|#39|lt|gt);/g, (_, e) => plain[e]));
    if (fs.existsSync(chosen)) return chosen;
  }
  return path.join(user, "Builds");
}
