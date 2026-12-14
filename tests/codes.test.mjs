// Links to builds: the sites PoB imports from, without any request
import assert from "node:assert/strict";
import test from "node:test";
import { rawUrl } from "../src/codes.mjs";

test("a link to a build gives the address of its code", () => {
  for (const [link, raw] of [
    ["https://pobb.in/AbC_1-2", "https://pobb.in/AbC_1-2/raw"],
    ["https://maxroll.gg/poe2/pob/os3rg0yo", "https://maxroll.gg/poe2/api/pob/os3rg0yo"],
    ["https://www.maxroll.gg/poe2/pob/os3rg0yo/", "https://maxroll.gg/poe2/api/pob/os3rg0yo"],
    ["https://pob.codes/b/AbC_1-2?x=1", "https://api.pob.codes/AbC_1-2/raw"],
    ["https://poe2db.tw/pob/AbC12", "https://poe2db.tw/pob/AbC12/raw"],
    ["https://pastebin.com/AbC12", "https://pastebin.com/raw/AbC12"],
    ["https://rentry.co/AbC12", "https://rentry.co/AbC12/raw"],
  ]) assert.equal(rawUrl(link), raw);
});

test("poe.ninja is never queried, and other sites are refused", () => {
  assert.throws(() => rawUrl("https://poe.ninja/poe2/pob/1234"), /never queries poe\.ninja.*clipboard/);
  for (const link of ["https://example.com/x", "https://maxroll.gg/poe2/build-guides/x", "https://pob.codes/b/../../x"]) assert.throws(() => rawUrl(link), /Supported links/);
  assert.throws(() => rawUrl("http://pobb.in/x"), /https/);
});
