// Claude Desktop passes every extension option as an environment variable, empty or as an unfilled "${user_config.x}".
import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import test from "node:test";
import { buildsDir, enabled, setting, windows } from "../src/locate.mjs";

test("unfilled or empty settings are ignored", () => {
  const keep = { ...process.env };
  try {
    process.env.POB_MCP_BUILDS_DIR = "${user_config.builds_dir}";
    assert.equal(setting("POB_MCP_BUILDS_DIR"), undefined);
    assert.match(buildsDir(), /Path of Building \(PoE2\)[\\/]Builds$/);
    process.env.POB_MCP_BUILDS_DIR = "";
    assert.equal(setting("POB_MCP_BUILDS_DIR"), undefined);
    process.env.POB_MCP_BUILDS_DIR = "D:\\Builds";
    assert.equal(buildsDir(), "D:\\Builds");
    for (const [v, on] of [["1", true], ["true", true], ["false", false], ["", false], ["${user_config.offline}", false]]) {
      process.env.POB_MCP_OFFLINE = v;
      assert.equal(enabled("POB_MCP_OFFLINE"), on, v);
    }
  } finally {
    for (const k of ["POB_MCP_BUILDS_DIR", "POB_MCP_OFFLINE"]) if (k in keep) process.env[k] = keep[k]; else delete process.env[k];
  }
});

test("the Builds folder is the one PoB uses: Documents moved by OneDrive, a portable PoB, a folder chosen in its options", () => {
  const keep = { env: process.env.POB_MCP_BUILDS_DIR, documents: windows.documents };
  const tmp = fs.mkdtempSync(path.join(os.tmpdir(), "pob-folders-"));
  try {
    delete process.env.POB_MCP_BUILDS_DIR;
    const docs = path.join(tmp, "OneDrive", "Documents"), user = path.join(docs, "Path of Building (PoE2)");
    const pob = path.join(tmp, "PoB"), mine = path.join(tmp, "Mine & yours");
    for (const d of [user, pob, mine]) fs.mkdirSync(d, { recursive: true });
    fs.writeFileSync(path.join(pob, "Launch.lua"), "");
    fs.writeFileSync(path.join(pob, "installed.cfg"), "");
    windows.documents = () => docs;
    assert.equal(buildsDir(pob), path.join(user, "Builds"));
    assert.equal(buildsDir(), path.join(user, "Builds"));
    fs.writeFileSync(path.join(user, "Settings.xml"), `<PathOfBuilding>\n<Misc buildPath="${mine.replace(/&/g, "&amp;")}/" connectionProtocol="0"/>\n</PathOfBuilding>`);
    assert.equal(buildsDir(pob), mine);
    fs.rmSync(mine, { recursive: true });
    assert.equal(buildsDir(pob), path.join(user, "Builds"), "a folder that is gone: PoB's default");
    fs.rmSync(path.join(pob, "installed.cfg"));
    assert.equal(buildsDir(pob), path.join(pob, "Builds"), "portable");
  } finally {
    windows.documents = keep.documents;
    if (keep.env === undefined) delete process.env.POB_MCP_BUILDS_DIR; else process.env.POB_MCP_BUILDS_DIR = keep.env;
    fs.rmSync(tmp, { recursive: true, force: true });
  }
});
