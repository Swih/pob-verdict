// Claude Desktop passes every extension option as an environment variable, empty or as an unfilled "${user_config.x}".
import assert from "node:assert/strict";
import test from "node:test";
import { buildsDir, enabled, setting } from "../src/locate.mjs";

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
