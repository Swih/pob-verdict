// The way in: what a player without Node.js, or with a broken install, is told instead of "failed to connect".
// Nothing here goes on the network: downloads point at a name that cannot exist.
import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { after, test } from "node:test";
import { fileURLToPath } from "node:url";
import { engineNode, fits } from "../src/engine-node.mjs";

const root = path.join(path.dirname(fileURLToPath(import.meta.url)), "..");
const tmp = fs.mkdtempSync(path.join(os.tmpdir(), "pob verdict é-"));
after(() => fs.rmSync(tmp, { recursive: true, force: true }));
const WINDOWS = ["C:\\Windows\\System32", "C:\\Windows", "C:\\Windows\\System32\\WindowsPowerShell\\v1.0"].join(";");
const NO_NET = "https://nodejs.invalid/node.zip";
const win = process.platform === "win32";

// Starts launch.cmd as the plugins do and calls pob_status
function client(launcher, env) {
  return new Promise((resolve, reject) => {
    const vars = { ...process.env, POB_VERDICT_NODE_URL: NO_NET, ...env };
    for (const k of Object.keys(vars)) if (/^path$/i.test(k)) delete vars[k];
    vars.PATH = env.PATH ?? WINDOWS;
    const p = spawn("cmd", ["/d", "/c", "call", launcher + " "], { env: vars, cwd: tmp, windowsHide: true });
    const send = (m) => p.stdin.write(JSON.stringify({ jsonrpc: "2.0", ...m }) + "\n");
    const got = {};
    let buf = "";
    p.on("error", reject);
    p.on("exit", (code) => resolve({ ...got, code }));
    p.stdout.on("data", (d) => {
      buf += d;
      for (let i; (i = buf.indexOf("\n")) >= 0; buf = buf.slice(i + 1)) {
        const m = JSON.parse(buf.slice(0, i));
        if (m.id === 1) { got.init = m.result; send({ method: "notifications/initialized" }); send({ id: 2, method: "tools/list" }); }
        if (m.id === 2) { got.tools = m.result.tools; send({ id: 3, method: "tools/call", params: { name: "pob_status", arguments: {} } }); }
        if (m.id === 3) { got.text = m.result.content[0].text; p.stdin.end(); }
      }
    });
    send({ id: 1, method: "initialize", params: { protocolVersion: "2025-06-18", capabilities: {}, clientInfo: { name: "test", version: "1" } } });
  });
}

test("no Node.js and no network: the app still connects, and the player is told what to do", { skip: !win, timeout: 60_000 }, async () => {
  // This PC can have Node.js in Program Files, and Windows gives each new process the real %ProgramFiles%: the launcher
  // tested here is a copy that does not look there
  const lines = fs.readFileSync(path.join(root, "src", "launch.cmd"), "latin1").split("\r\n");
  const kept = lines.filter((l) => !l.includes("%ProgramFiles%"));
  assert.equal(kept.length, lines.length - 1);
  fs.writeFileSync(path.join(tmp, "launch.cmd"), kept.join("\r\n"), "latin1");
  fs.copyFileSync(path.join(root, "src", "launch.ps1"), path.join(tmp, "launch.ps1"));
  const r = await client(path.join(tmp, "launch.cmd"), { POB_VERDICT_HOME: path.join(tmp, "a") });
  assert.equal(r.init.serverInfo.name, "pob-verdict"); // Claude Desktop drops the tools of a server with another name
  assert.match(r.init.instructions, /Call pob_status and tell the player/);
  assert.deepEqual(r.tools.map((t) => t.name), ["pob_status"]);
  assert.match(r.text, /needs Node\.js and could not download it: .*What to do: .*internet connection.*https:\/\/nodejs\.org/s);
});

test("files missing from the install: the reason, and how to repair it", { skip: !win, timeout: 60_000 }, async () => {
  const broken = path.join(tmp, "broken");
  fs.mkdirSync(path.join(broken, "src"), { recursive: true });
  for (const f of ["launch.cmd", "launch.ps1", "start.mjs"]) fs.copyFileSync(path.join(root, "src", f), path.join(broken, "src", f));
  fs.writeFileSync(path.join(broken, "package.json"), JSON.stringify({ dependencies: {} }));
  const r = await client(path.join(broken, "src", "launch.cmd"), { POB_VERDICT_HOME: path.join(tmp, "b"), PATH: path.dirname(process.execPath) + ";" + WINDOWS });
  assert.match(r.text, /could not start: .*server\.mjs.*run the installer again/s);
});

test("the PC's own Node.js is used when it fits, and a node.exe in the player's folder never is", { skip: !win, timeout: 60_000 }, async () => {
  fs.writeFileSync(path.join(tmp, "node.exe"), "not a program"); // the current folder of the test above and of this one
  const r = await client(path.join(root, "src", "launch.cmd"), { POB_VERDICT_HOME: path.join(tmp, "c"), PATH: path.dirname(process.execPath) + ";" + WINDOWS });
  assert.ok(r.tools.length > 20, JSON.stringify(r.tools.map((t) => t.name)));
  assert.equal(r.code, 0);
  assert.ok(!fs.existsSync(path.join(tmp, "c", "node")), "nothing downloaded");
});

test("the engine gets a real x64 Node.js when an app runs the server inside itself", { skip: !win, timeout: 60_000 }, async () => {
  assert.ok(fits("20 x64") && fits("24 x64") && !fits("18 x64") && !fits("24 arm64") && !fits(null));
  assert.equal(await engineNode(), process.execPath);
  const before = { ...process.env };
  try {
    process.env.POB_VERDICT_HOME = path.join(tmp, "d");
    process.env.POB_VERDICT_NODE_URL = NO_NET;
    process.env.PATH = path.dirname(process.execPath) + ";" + WINDOWS;
    assert.equal((await engineNode({ embedded: true })).toLowerCase(), path.join(path.dirname(process.execPath), "node.exe").toLowerCase());
    process.env.PATH = WINDOWS;
    await assert.rejects(engineNode({ embedded: true }), /needs Node\.js and could not download it/);
    // Ours, once it is there
    const own = path.join(tmp, "d", "node", "node.exe");
    fs.mkdirSync(path.dirname(own), { recursive: true }); fs.writeFileSync(own, "");
    assert.equal(await engineNode({ arch: "arm64" }), own);
  } finally {
    for (const k of ["POB_VERDICT_HOME", "POB_VERDICT_NODE_URL", "PATH"]) if (before[k] === undefined) delete process.env[k]; else process.env[k] = before[k];
  }
});

test("the plugins start the launcher, and the installer's files are in the bundle", () => {
  const json = (f) => JSON.parse(fs.readFileSync(path.join(root, f), "utf8"));
  const claude = json(".claude-plugin/plugin.json").mcpServers.pob, codex = json(".codex-plugin/mcp.json").mcpServers.pob;
  // The trailing space has the path quoted: without it, cmd cuts a path with "(" or "&" in it
  for (const s of [claude, codex]) { assert.equal(s.command, "cmd"); assert.match(s.args.at(-1), /src[\\/]launch\.cmd $/); }
  assert.match(fs.readFileSync(path.join(root, "src", "launch.cmd"), "latin1"), /^@echo off\r\n/, "cmd.exe loses its labels without CRLF");
  // PowerShell 5 reads a script without a byte order mark in the PC's own encoding
  for (const f of ["install.ps1", "src/launch.ps1"]) assert.doesNotMatch(fs.readFileSync(path.join(root, f), "latin1"), /[^\x00-\x7f]/, `${f} must stay ASCII`);
  const build = fs.readFileSync(path.join(root, "scripts", "build-mcpb.mjs"), "utf8");
  for (const d of ["src", "skills", ".claude-plugin", ".codex-plugin", ".agents"]) assert.ok(build.includes(`"${d}"`), `${d} is not in the bundle`);
});
