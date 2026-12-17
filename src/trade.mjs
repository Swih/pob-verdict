// Trade search links. The address of a search on the trade site is the search itself (JSON, gzip, base64url), so a
// link is made here without any request: only the player opens it.
import { gzipSync, gunzipSync } from "node:zlib";

// The trade sites a link can open: www.pathofexile.com/trade2 by default, pathofexile2.com/trade on request
export const SITES = { "pathofexile.com": "https://www.pathofexile.com/trade2/search/poe2/", "pathofexile2.com": "https://pathofexile2.com/trade/search/poe2/" };
// The challenge league when this version came out, used until the player names theirs
export const CURRENT_LEAGUE = "Conquerors of Wraeclast";

export function encodeSearch(query) {
  const z = gzipSync(JSON.stringify(query), { level: 9 });
  z[8] = 0; z[9] = 10; // the header the site's own links have, whatever the system
  return z.toString("base64url");
}
export const decodeSearch = (link) => JSON.parse(gunzipSync(Buffer.from(String(link).split("/").pop(), "base64url")).toString());
export const tradeLink = (query, league, site) => `${SITES[site] ?? SITES["pathofexile.com"]}${encodeURIComponent(league)}/${encodeSearch(query)}`;

// The bridge gives queries ("trade_search": {...}): each becomes the link the player opens
export function withTradeLinks(value, league, site) {
  if (Array.isArray(value)) return value.map((v) => withTradeLinks(v, league, site));
  if (!value || typeof value !== "object") return value;
  return Object.fromEntries(Object.entries(value).map(([k, v]) =>
    [k, k === "trade_search" && v && typeof v === "object" ? tradeLink(v, league, site) : withTradeLinks(v, league, site)]));
}
