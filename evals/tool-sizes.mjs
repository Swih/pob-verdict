// Size of each tool definition as an MCP client receives it (tools/list): what every session pays in context
import path from "node:path";
import { fileURLToPath } from "node:url";
import { Client } from "@modelcontextprotocol/sdk/client/index.js";
import { StdioClientTransport } from "@modelcontextprotocol/sdk/client/stdio.js";

const here = path.dirname(fileURLToPath(import.meta.url));
const client = new Client({ name: "tool-sizes", version: "1" });
await client.connect(new StdioClientTransport({ command: process.execPath, args: [path.join(here, "..", "src", "server.mjs")], stderr: "ignore" }));
const { tools } = await client.listTools();
const rows = tools.map((t) => [t.name, JSON.stringify(t).length, (t.description || "").length]).sort((a, b) => b[1] - a[1]);
const total = rows.reduce((s, r) => s + r[1], 0);
for (const [n, all, d] of rows) console.log(`${String(all).padStart(6)} ${String(d).padStart(5)}  ${n}`);
console.log(`${String(total).padStart(6)} total bytes, ${tools.length} tools, about ${Math.round(total / 4)} tokens`);
await client.close();
