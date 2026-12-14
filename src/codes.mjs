// PoB export codes and build sources. Decoding happens here (Node's zlib), not in Lua.
import fs from "node:fs";
import path from "node:path";
import zlib from "node:zlib";

const MAX_BYTES = 4 * 1024 * 1024;
const UA = "pob-verdict";

export function decodeCode(code) {
  const clean = String(code).trim().replace(/\s+/g, "");
  if (!/^[A-Za-z0-9_\-+/=]+$/.test(clean)) throw new Error("This does not look like a Path of Building code.");
  let xml;
  try { xml = zlib.inflateSync(Buffer.from(clean.replace(/-/g, "+").replace(/_/g, "/"), "base64"), { maxOutputLength: MAX_BYTES }).toString("utf8"); }
  catch { throw new Error("Could not decode this Path of Building code (truncated or not a PoB code)."); }
  if (!/<PathOfBuilding2\b/.test(xml)) {
    if (/<PathOfBuilding\b/.test(xml)) throw new Error("This is a Path of Exile 1 build; this server handles PoE2 builds only.");
    throw new Error("Decoded data is not a Path of Building build.");
  }
  return xml;
}

export function encodeCode(xml) {
  return zlib.deflateSync(Buffer.from(xml, "utf8"), { level: 9 }).toString("base64").replace(/\+/g, "-").replace(/\//g, "_");
}

// Only well-known public sites, most of those PoB imports from; the URL comes from the user.
export function rawUrl(input) {
  let u;
  try { u = new URL(input); } catch { throw new Error("Invalid URL."); }
  if (u.protocol !== "https:") throw new Error("Only https links are supported.");
  const host = u.hostname.replace(/^www\./, "");
  const id = u.pathname.split("/").filter(Boolean);
  const pob = /^\/(?:poe2\/)?(?:pob|b)\/([\w-]+)\/?$/.exec(u.pathname)?.[1];
  if (host === "pobb.in" && id[0]) return `https://pobb.in/${id[0]}/raw`;
  if (host === "pastebin.com" && id.length) return `https://pastebin.com/raw/${id[id.length - 1]}`;
  if (host === "rentry.co" || host === "rentry.org") return `https://${host}/${id[0]}/raw`;
  if (host === "maxroll.gg" && pob) return `https://maxroll.gg/poe2/api/pob/${pob}`;
  if (host === "pob.codes" && pob) return `https://api.pob.codes/${pob}/raw`;
  if (host === "poe2db.tw" && pob) return `https://poe2db.tw/pob/${pob}/raw`;
  if (/^poe2?\.ninja$/.test(host)) throw new Error("PoB Verdict never queries poe.ninja. Ask the player to open this page, copy its Path of Building code, and say so: pob_load_build {\"clipboard\": true}.");
  throw new Error("Supported links: pobb.in, maxroll.gg/poe2/pob, pob.codes, poe2db.tw/pob, pastebin.com, rentry.co. For other sites, copy the PoB code and pass it as 'code'.");
}

export async function fetchCode(url) {
  const res = await fetch(rawUrl(url), { headers: { "User-Agent": UA }, redirect: "follow", signal: AbortSignal.timeout(20_000) });
  if (!res.ok) throw new Error(`Link returned HTTP ${res.status}.`);
  const text = await res.text();
  if (text.length > MAX_BYTES) throw new Error("Build too large.");
  return text.trim();
}

export function readBuildFile(file) {
  const p = path.resolve(file);
  const st = fs.statSync(p);
  if (st.size > MAX_BYTES) throw new Error("File too large.");
  const text = fs.readFileSync(p, "utf8").trim();
  return text.startsWith("<") ? text : decodeCode(text);
}
