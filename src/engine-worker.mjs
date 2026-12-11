// Child process that hosts Path of Building's Lua engine. It loads PoB's own lua51.dll (LuaJIT) with koffi,
// so the Lua dialect always matches the PoB version. Runs out of process so a Lua crash or hang cannot take
// the MCP server down, and so PoB's console output never reaches the MCP stdio channel.
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import koffi from "koffi";

const here = path.dirname(fileURLToPath(import.meta.url));
const pob = JSON.parse(process.argv[2]);

function send(msg) { process.send(msg); }

const kernel32 = koffi.load("kernel32.dll");
const SetDllDirectoryW = kernel32.func("int __stdcall SetDllDirectoryW(const char16_t *path)");
SetDllDirectoryW(pob.runtime); // PoB's DLLs (zlib1, lua-utf8, VC runtime) resolve from its own folder

const lib = koffi.load(path.join(pob.runtime, "lua51.dll"));
const luaL_newstate = lib.func("void *luaL_newstate()");
const luaL_openlibs = lib.func("void luaL_openlibs(void *L)");
const luaL_loadbuffer = lib.func("int luaL_loadbuffer(void *L, const char *buff, size_t sz, const char *name)");
const lua_pcall = lib.func("int lua_pcall(void *L, int nargs, int nresults, int errfunc)");
const lua_pushlstring = lib.func("void lua_pushlstring(void *L, const char *s, size_t len)");
const lua_tolstring = lib.func("const char *lua_tolstring(void *L, int idx, void *len)");
const lua_settop = lib.func("void lua_settop(void *L, int idx)");

const L = luaL_newstate();
luaL_openlibs(L);

function check(rc, what) {
  if (rc === 0) return;
  const err = lua_tolstring(L, -1, null) ?? "?";
  lua_settop(L, -2);
  throw new Error(`${what}: ${err}`);
}

// Runs a chunk; string arguments are pushed on the stack (no quoting issues); returns its first result as string.
function run(code, name, ...args) {
  check(luaL_loadbuffer(L, code, Buffer.byteLength(code, "utf8"), "=" + name), `load ${name}`);
  for (const a of args) lua_pushlstring(L, a, Buffer.byteLength(a, "utf8"));
  check(lua_pcall(L, args.length, 1, 0), name);
  const out = lua_tolstring(L, -1, null);
  lua_settop(L, -2);
  return out;
}

const fwd = (p) => p.replaceAll("\\", "/");
process.chdir(pob.src); // PoB loads Modules/, Data/, TreeData/ relative to the working directory

const t0 = Date.now();
run(`
  local rt = ...
  arg = {}
  package.path = rt .. "/lua/?.lua;" .. rt .. "/lua/?/init.lua;" .. package.path
  package.cpath = rt .. "/?.dll;" .. package.cpath
  -- PoB talks a lot on the console; keep it off stdout entirely
  local quiet = os.getenv("POB_MCP_DEBUG") ~= "1"
  print = function(...) if not quiet then local t = {} for i = 1, select("#", ...) do t[i] = tostring((select(i, ...))) end io.stderr:write(table.concat(t, "\\t"), "\\n") end end
`, "preamble", fwd(pob.runtime));

const wrapper = fs.readFileSync(path.join(pob.shim, "HeadlessWrapper.lua"), "utf8")
  .replace(/^#@/, "--")
  .replace('dofile("_SimpleGraphic.def.lua")', `dofile(${JSON.stringify(fwd(path.join(pob.shim, "_SimpleGraphic.def.lua")))})`)
  .replace("io.read(\"*l\")", "");
// HeadlessWrapper redefines ConPrintf through _SimpleGraphic.def.lua: silence it right after, before any work
run(`local f = assert(loadstring(...)) local ok, e = pcall(f) if not ok then error(e, 0) end return (launch and launch.promptMsg) or ""`, "HeadlessWrapper", wrapper);
run(`ConPrintf = function(fmt, ...) print(string.format(fmt, ...)) end`, "quiet");
const prompt = run(`return (launch and launch.promptMsg) or ""`, "check");
if (prompt) throw new Error("PoB failed to start: " + prompt);
run(`dofile(...)`, "zlib_ffi", fwd(path.join(here, "lua", "zlib_ffi.lua")));
// The bridge is split in parts (the Anthropic directory refuses files over 256 KiB). They run as one chunk, in file
// order, so they share their locals; error positions are given back per part.
const bridgeDir = path.join(here, "lua", "bridge");
const bridgeParts = [];
let bridgeSrc = "";
for (const f of fs.readdirSync(bridgeDir).filter((n) => n.endsWith(".lua")).sort()) {
  const text = fs.readFileSync(path.join(bridgeDir, f), "utf8").replace(/\r\n/g, "\n");
  bridgeParts.push({ f, start: bridgeSrc.split("\n").length });
  bridgeSrc += text.endsWith("\n") ? text : text + "\n";
}
const bridgePos = (s) => typeof s === "string" ? s.replace(/\bbridge:(\d+)/g, (m, n) => {
  const part = bridgeParts.findLast((p) => p.start <= +n);
  return part ? `${part.f}:${+n - part.start + 1}` : m;
}) : s;
try {
  run(`local f = assert(loadstring(..., "=bridge")) f()`, "bridge", bridgeSrc);
} catch (e) { throw new Error(bridgePos(e.message)); }
const version = run(`return launch and launch.versionNumber or "?"`, "version");

send({ type: "ready", ms: Date.now() - t0, version });

process.on("message", (msg) => {
  if (msg?.type !== "call") return;
  let reply;
  try {
    const out = run(`return PobMcp_call(...)`, "call", msg.fn, JSON.stringify(msg.args ?? {}));
    reply = JSON.parse(out);
    if (!reply.ok) { reply.error = bridgePos(reply.error); reply.traceback = bridgePos(reply.traceback); }
  } catch (e) {
    reply = { ok: false, error: String(e.message || e) };
  }
  send({ type: "result", id: msg.id, ...reply });
});
process.on("disconnect", () => process.exit(0));
