// Owns the engine worker: starts it on first use, serialises calls, restarts it after a crash or a hang
// and reloads the last known state of the build so the conversation can go on.
import { fork } from "node:child_process";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { engineNode } from "./engine-node.mjs";
import { readVersion } from "./locate.mjs";
import { engineDlls } from "./pob-app.mjs";
import { choosePob, pobKey } from "./pob-source.mjs";
import { resolveShim } from "./shim.mjs";

const here = path.dirname(fileURLToPath(import.meta.url));
const MUTATING = new Set(["load_xml", "new_build", "apply"]);
const UNDO_STEPS = 30;
const NEWER_POB_CHECK_MS = 30 * 60_000;

export class Engine {
  constructor({ callTimeoutMs = 90_000, startTimeoutMs = 120_000, log = () => {} } = {}) {
    Object.assign(this, { callTimeoutMs, startTimeoutMs, log });
    this.child = null; this.ready = null; this.queue = Promise.resolve(); this.seq = 0; this.pending = new Map();
    this.lastXml = null; this.lastName = null; this.info = null;
    this.history = []; // builds before each change, for pob_undo
    this.tag = null; // the caller's state for the current build (the file it is synced with), restored by undo
    this.avoid = new Set(); // PoB versions this server cannot run: a later one is tried again
  }

  #choose(options = {}) { return choosePob({ log: this.log, avoid: this.avoid, ...options }); }

  start() {
    if (this.ready) return this.ready;
    this.ready = this.#boot();
    this.ready.catch(() => { this.ready = null; });
    return this.ready;
  }

  // Picks the PoB (and fetches it if need be) before the first call needs it
  prepare() {
    this.#node().catch((e) => this.log(e.message));
    this.preparing ??= this.#choose().then((pob) => { if (!this.info) this.nextPob ??= pob; }).catch((e) => this.log(e.message));
  }

  // Asked again after a failure: the player may have fixed it
  #node() { return this.node ??= engineNode({ log: this.log }).catch((e) => { this.node = null; throw e; }); }

  async #boot() {
    const node = await this.#node(); // without one, no PoB would start: not PoB's fault
    if (node !== process.execPath) this.log(`The engine runs on ${node}`);
    await this.preparing;
    const pob = this.nextPob ?? await this.#choose();
    this.nextPob = null;
    if (pob.channel === "folder") return this.#launch(pob);
    // A PoB that came out after this version of PoB Verdict may have changed too much: then run one that works
    let problem, info;
    this.trying = true; // a worker that stops now does not end this start
    try { info = await this.#launch(pob); if (info.compat.compatible) return info; problem = `it no longer has ${info.compat.missing.slice(0, 3).join(", ")}`; }
    catch (e) { problem = /^Error: (.+)/m.exec(e.message)?.[1].trim() ?? e.message.split("\n")[0]; }
    finally { this.trying = false; }
    this.avoid.add(pobKey(pob));
    let other, none;
    try { other = await this.#choose(); } catch (e) { none = e.message; }
    if (!other || this.avoid.has(pobKey(other))) { if (info) return info; throw new Error(none ? `${none} (What failed: ${problem})` : problem); }
    const what = pob.channel === "dev" ? `development version of ${pob.date}` : pob.version;
    this.log(`PoB ${what} does not work with this version of PoB Verdict: ${problem}`);
    try { this.child?.kill(); } catch {}
    this.child = null;
    return this.#launch({ ...other, note: `PoB ${what} does not work with this version of PoB Verdict (${problem}), so a copy of ${other.version} is used. Update ${pob.newer_release ? "Path of Building (pob_update)" : "PoB Verdict"}.` });
  }

  async #launch(pob) {
    const node = await this.#node();
    const shim = await resolveShim(pob);
    pob.shim = shim.dir;
    pob.dlls = pob.layout === "installed" ? await engineDlls(pob) : pob.runtime;
    this.diskVersion = pob.version; this.lastVersionCheck = this.lastNewerCheck = Date.now();
    const info = await new Promise((resolve, reject) => {
      const child = fork(path.join(here, "engine-worker.mjs"), [JSON.stringify(pob)], {
        execPath: node, execArgv: [], stdio: ["ignore", "pipe", "pipe", "ipc"], windowsHide: true,
      });
      this.child = child;
      const debug = process.env.POB_MCP_DEBUG === "1";
      child.stdout.on("data", (d) => { if (debug) this.log(String(d)); });
      child.stderr.on("data", (d) => { if (debug) this.log(String(d)); else this.lastStderr = String(d).slice(-2000); });
      const timer = setTimeout(() => { reject(new Error("PoB engine did not start in time")); this.kill(); }, this.startTimeoutMs);
      child.on("message", (msg) => {
        if (msg.type === "ready") {
          clearTimeout(timer);
          this.info = { ...pob, diskVersion: pob.version, version: msg.version || pob.version, startMs: msg.ms, shim };
          // "0.25.0" is also what the development version calls itself
          this.info.label = pob.channel === "dev" ? `${this.info.version}, development version of ${pob.date} (${pob.commit})` : this.info.version;
          this.log(`PoB ${this.info.label} (${pob.layout}, headless files: ${shim.source}) ready in ${msg.ms} ms`);
          resolve(this.info);
        } else if (msg.type === "result") {
          const p = this.pending.get(msg.id);
          if (p) { this.pending.delete(msg.id); clearTimeout(p.timer); p.resolve(msg); }
        }
      });
      child.on("exit", (code) => {
        clearTimeout(timer);
        const err = new Error(`PoB engine stopped (exit ${code}). ${this.lastStderr ? "Last output: " + this.lastStderr.trim() : ""}`);
        for (const p of this.pending.values()) { clearTimeout(p.timer); p.reject(err); }
        this.pending.clear();
        if (this.child === child) { this.child = null; if (!this.trying) this.ready = null; }
        reject(err);
      });
    });
    // Check that every PoB internal we rely on still exists in this PoB version
    const id = ++this.seq;
    const check = await new Promise((resolve) => {
      this.pending.set(id, { resolve, reject: () => resolve({ ok: false }), timer: setTimeout(() => resolve({ ok: false }), 30_000) });
      this.child.send({ type: "call", id, fn: "selfcheck", args: {} });
    });
    info.compat = check.ok ? check.result : { compatible: false, missing: ["selfcheck failed"] };
    if (!info.compat.compatible) this.log(`WARNING: PoB ${info.version} changed internals this server uses: ${info.compat.missing.join(", ")}`);
    return info;
  }

  // PoB changed since the engine started: the install updated itself, or a newer PoB came out and its copy is ready.
  // The restart loads the current build again.
  #pobUpdated() {
    if (!this.child || !this.info || Date.now() - (this.lastVersionCheck || 0) < 30_000) return false;
    this.lastVersionCheck = Date.now();
    if (this.nextPob) { this.log(`Newer Path of Building (${this.nextPob.version}): restarting the engine on it`); this.kill(); return true; }
    const v = this.info.channel === "installed" ? readVersion(this.info.root) : this.diskVersion;
    if (v && this.diskVersion && v !== this.diskVersion) {
      this.log(`Path of Building updated ${this.diskVersion} -> ${v}: restarting the engine on the new version`);
      this.kill();
      return true;
    }
    if (Date.now() - this.lastNewerCheck > NEWER_POB_CHECK_MS) {
      this.lastNewerCheck = Date.now();
      const info = this.info;
      this.#choose().then((pob) => {
        if (this.info !== info) return;
        info.newer_release = pob.newer_release; // came out during this conversation: the player is told
        if (!pob.note && pob.root !== info.root) this.nextPob = pob;
      }).catch(() => {});
    }
    return false;
  }

  // Looks for the newest PoB now and restarts on it when it is another one; the build stays loaded
  async update() {
    const from = this.info;
    const pob = await this.#choose({ force: true });
    if (from && this.child && from.root === pob.root && from.diskVersion === pob.version) { Object.assign(from, { newer_release: pob.newer_release }); return { changed: false, downloaded: pob.downloaded }; }
    const restart = this.queue.catch(() => {}).then(async () => {
      this.kill();
      this.nextPob = pob;
      await this.start();
      if (this.lastXml) await this.#send("load_xml", { xml: this.lastXml, name: this.lastName }, this.callTimeoutMs);
    });
    this.queue = restart.catch(() => {});
    await restart;
    return { changed: !!from, downloaded: pob.downloaded };
  }

  kill() { try { this.child?.kill(); } catch {} this.child = null; this.ready = null; }

  // Raw call to the worker (no queueing, no recovery).
  async #send(fn, args, timeoutMs) {
    await this.start();
    const id = ++this.seq;
    return new Promise((resolve, reject) => {
      const timer = setTimeout(() => {
        this.pending.delete(id);
        reject(new Error(`PoB engine timed out after ${Math.round(timeoutMs / 1000)} s on '${fn}'; it was restarted.`));
        this.kill();
      }, timeoutMs);
      this.pending.set(id, { resolve, reject, timer });
      this.child.send({ type: "call", id, fn, args });
    });
  }

  // Queued call with automatic recovery: if the worker died, restart it and restore the last build first.
  call(fn, args = {}, { timeoutMs = this.callTimeoutMs, record = true } = {}) {
    const job = this.queue.then(async () => {
      this.#pobUpdated();
      if (!this.child && this.lastXml && fn !== "load_xml" && fn !== "new_build") {
        await this.#send("load_xml", { xml: this.lastXml, name: this.lastName }, this.callTimeoutMs);
      }
      const res = await this.#send(fn, args, timeoutMs);
      const mutating = MUTATING.has(fn) || (fn === "config" && args.set);
      if (!res.ok) {
        // A refused change (a bad class, an item PoB cannot read…) may have been half applied, or may have started
        // a new build: go back to the last good one, so the build and the undo history stay as they were
        if (mutating && this.lastXml && this.child) {
          try { await this.#send("load_xml", { xml: this.lastXml, name: this.lastName }, this.callTimeoutMs); } catch {}
        }
        throw Object.assign(new Error(res.error), { traceback: res.traceback });
      }
      if (mutating) {
        const snap = await this.#send("export", {}, this.callTimeoutMs);
        if (snap.ok) {
          if (record && this.lastXml) {
            this.history.push({ xml: this.lastXml, name: this.lastName, tag: this.tag, undoes: fn === "config" ? "config set" : fn });
            if (this.history.length > UNDO_STEPS) this.history.shift();
          }
          this.lastXml = snap.result.xml; this.lastName = args.name ?? this.lastName;
        }
      }
      return res.result;
    });
    this.queue = job.catch(() => {});
    return job;
  }

  // Puts back the build as it was before the last change (apply, config set, or loading another build)
  async undo() {
    const prev = this.history.pop();
    if (!prev) throw new Error(this.undone ? "Nothing left to undo: the build is back to the first state of this session (or the oldest of the 30 steps kept)." : "Nothing to undo: no change was made to a build in this session.");
    try {
      const summary = await this.call("load_xml", { xml: prev.xml, name: prev.name }, { record: false });
      this.tag = prev.tag;
      this.undone = true;
      return { undone: prev.undoes, undo_steps_left: this.history.length, summary };
    } catch (e) { this.history.push(prev); throw e; }
  }

  close() { this.kill(); }
}
