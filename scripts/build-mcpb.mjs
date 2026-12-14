// Builds dist/pob-verdict-<version>.mcpb, the one-click install for Claude Desktop (MCP Bundle format):
// the server, PoB's two headless files and production dependencies, packed with Anthropic's mcpb CLI.
// install.ps1 installs the same file as a plugin for Claude Code and Codex, under a name without a version:
// attach both files to the release.
// Windows only, like Path of Building: koffi's native binary is installed for the machine that runs this.
import { execFileSync } from "node:child_process";
import crypto from "node:crypto";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const root = path.join(path.dirname(fileURLToPath(import.meta.url)), "..");
const pkg = JSON.parse(fs.readFileSync(path.join(root, "package.json"), "utf8"));
const manifest = JSON.parse(fs.readFileSync(path.join(root, "manifest.json"), "utf8"));
if (manifest.version !== pkg.version) throw new Error(`manifest.json is ${manifest.version}, package.json is ${pkg.version}`);

const dist = path.join(root, "dist");
const stage = path.join(dist, "mcpb");
const out = path.join(dist, `pob-verdict-${pkg.version}.mcpb`);
fs.rmSync(stage, { recursive: true, force: true });
fs.mkdirSync(stage, { recursive: true });
for (const f of ["manifest.json", "icon.png", "LICENSE", "README.md", "package.json", "package-lock.json", "src", "pob-shim", "skills", ".claude-plugin", ".codex-plugin", ".agents"]) {
  fs.cpSync(path.join(root, f), path.join(stage, f), { recursive: true });
}

const npm = process.platform === "win32" ? "npm.cmd" : "npm";
const npx = process.platform === "win32" ? "npx.cmd" : "npx";
const run = (cmd, args) => execFileSync(cmd, args, { cwd: stage, stdio: "inherit", shell: process.platform === "win32" });
run(npm, ["ci", "--omit=dev", "--no-audit", "--no-fund"]);
fs.rmSync(path.join(stage, "package-lock.json"));
run(npx, ["--yes", "@anthropic-ai/mcpb@2.1.2", "validate", "manifest.json"]);
fs.rmSync(out, { force: true });
run(npx, ["--yes", "@anthropic-ai/mcpb@2.1.2", "pack", ".", path.relative(stage, out)]); // relative: the Windows shell splits paths with spaces

// Without the version: install.ps1 takes it from releases/latest/download
fs.copyFileSync(out, path.join(dist, "pob-verdict.mcpb"));
const sha = crypto.createHash("sha256").update(fs.readFileSync(out)).digest("hex");
console.log(`\n${path.relative(root, out)}  ${(fs.statSync(out).size / 1e6).toFixed(1)} MB  sha256 ${sha}`);
