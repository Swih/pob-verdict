// PoB export codes and build sources. Decoding happens here (Node's zlib), not in Lua.
import fs from "node:fs";
import path from "node:path";
import zlib from "node:zlib";

const MAX_BYTES = 4 * 1024 * 1024;
const UA = "pob-verdict/0.11 (+local MCP server)";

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

// Only well-known public paste sites; the URL comes from the user.
function rawUrl(input) {
  let u;
  try { u = new URL(input); } catch { throw new Error("Invalid URL."); }
  if (u.protocol !== "https:") throw new Error("Only https links are supported.");
  const host = u.hostname.replace(/^www\./, "");
  const id = u.pathname.split("/").filter(Boolean);
  if (host === "pobb.in" && id[0]) return `https://pobb.in/${id[0]}/raw`;
  if (host === "pastebin.com" && id.length) return `https://pastebin.com/raw/${id[id.length - 1]}`;
  if (host === "rentry.co" || host === "rentry.org") return `https://${host}/${id[0]}/raw`;
  throw new Error("Supported links: pobb.in, pastebin.com, rentry.co. For other sites, copy the PoB code and pass it as 'code'.");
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
