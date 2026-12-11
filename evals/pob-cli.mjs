#!/usr/bin/env node
// Calls one PoB Verdict tool from the shell, through the real MCP server, on a fresh copy of a build.
// For agents without MCP access and for quick checks:
//   node evals/pob-cli.mjs list
//   node evals/pob-cli.mjs pob_suggest_gems '{"limit":5}' [--build evals/fixtures/fireball-sorceress.txt]
//   node evals/pob-cli.mjs batch '[{"tool":"pob_optimize_tree","args":{"extra_points":5}},{"tool":"pob_what_if","args":{"scenarios":[{"tree_plan":1}]}}]'
// A batch runs its calls in one session, so a plan_id from one call works in the next.
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { Client } from "@modelcontextprotocol/sdk/client/index.js";
import { StdioClientTransport } from "@modelcontextprotocol/sdk/client/stdio.js";

const here = path.dirname(fileURLToPath(import.meta.url));
const args = process.argv.slice(2);
const bi = args.indexOf("--build");
const buildFile = bi >= 0 ? args.splice(bi, 2)[1] : path.join(here, "fixtures", "fireball-sorceress.txt");
const [name, json] = args;
if (!name) { console.error("usage: pob-cli.mjs list | <tool> [json args] | batch '[{tool,args}…]' [--build file]"); process.exit(2); }

const client = new Client({ name: "pob-cli", version: "1" });
await client.connect(new StdioClientTransport({ command: process.execPath, args: [path.join(here, "..", "src", "server.mjs")], stderr: "ignore" }));
try {
  if (name === "list") {
    const { tools } = await client.listTools();
    for (const t of tools) console.log(JSON.stringify({ name: t.name, description: t.description, input: t.inputSchema.properties }));
  } else {
    const code = fs.readFileSync(buildFile, "utf8").trim();
    const load = await client.callTool({ name: "pob_load_build", arguments: { code } });
    if (load.isError) throw new Error(load.content[0].text);
    const calls = name === "batch" ? JSON.parse(json) : [{ tool: name, args: json ? JSON.parse(json) : {} }];
    for (const c of calls) {
      if (!c.tool.startsWith("pob_")) c.tool = `pob_${c.tool}`;
      const res = await client.callTool({ name: c.tool, arguments: c.args ?? {} }, undefined, { timeout: 180_000 });
      if (name === "batch") console.log(`--- ${c.tool}`);
      console.log((res.isError ? "ERROR: " : "") + res.content.map((x) => x.text ?? "").join("\n"));
    }
  }
} finally {
  await client.close();
}
