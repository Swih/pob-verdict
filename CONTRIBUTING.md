# Contributing

A wrong number is the most useful thing you can report. Open an issue with the build (PoB code or pobb.in link), the question you asked, the answer, and what your own PoB shows.

## Code

Windows, Node.js 20 or later, and Path of Building (PoE2) installed.

```powershell
npm install
npm test
node scripts/pob-canary.mjs --force
node scripts/pob-canary.mjs --ref dev
```

- Numbers come from PoB. Do not reimplement its maths.
- Anything new used inside PoB goes into `M.selfcheck` (`src/lua/bridge/1-core.lua`), so that a PoB update that removes it is noticed at startup.
- A simulation leaves the build exactly as it was. The tests check it.
- No request to pathofexile.com or poe.ninja, and never a session cookie.
- Path of Exile 2 only.
- Do not copy code from GPL projects: PoB Verdict is MIT.
