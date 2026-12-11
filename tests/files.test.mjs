// The Anthropic directory refuses a plugin with any file over 256 KiB: keep every shipped source file under it.
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import test from "node:test";
import { fileURLToPath } from "node:url";

const root = path.join(path.dirname(fileURLToPath(import.meta.url)), "..");

test("every shipped source file stays under 256 KiB", () => {
  const big = [];
  const walk = (dir) => {
    for (const e of fs.readdirSync(dir, { withFileTypes: true })) {
      const p = path.join(dir, e.name);
      if (e.isDirectory()) walk(p);
      else if (fs.statSync(p).size > 240 * 1024) big.push(`${path.relative(root, p)} (${Math.round(fs.statSync(p).size / 1024)} KiB)`);
    }
  };
  for (const d of ["src", "skills", "pob-shim"]) if (fs.existsSync(path.join(root, d))) walk(path.join(root, d));
  assert.deepEqual(big, [], "split these files: the limit is 256 KiB, and 240 leaves room to grow");
});
