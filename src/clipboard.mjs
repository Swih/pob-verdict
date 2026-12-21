// PoB codes the player copies, read from the Windows clipboard so that nobody has to paste (or an assistant retype)
// codes of ten thousand characters. Only on request: one read, or a collection the player was told about, for 15
// minutes at most. Text that is not a PoE2 Path of Building code is never kept, returned or logged.
import { decodeCode } from "./codes.mjs";

const CF_UNICODETEXT = 13;
const COLLECT_MS = 15 * 60_000;
const MAX_CHARS = 400_000;
let api;
async function win() {
  if (api) return api;
  if (process.platform !== "win32") throw new Error("Reading the clipboard works on Windows only: paste the codes instead.");
  const { default: koffi } = await import("koffi");
  const user32 = koffi.load("user32.dll"), kernel32 = koffi.load("kernel32.dll");
  api = {
    koffi,
    sequence: user32.func("uint32_t __stdcall GetClipboardSequenceNumber()"),
    open: user32.func("int __stdcall OpenClipboard(void *owner)"),
    close: user32.func("int __stdcall CloseClipboard()"),
    get: user32.func("void * __stdcall GetClipboardData(uint32_t format)"),
    lock: kernel32.func("void * __stdcall GlobalLock(void *mem)"),
    unlock: kernel32.func("int __stdcall GlobalUnlock(void *mem)"),
    size: kernel32.func("size_t __stdcall GlobalSize(void *mem)"),
  };
  return api;
}

export async function readText() {
  const w = await win();
  // Another program can hold the clipboard for a moment
  for (let i = 0; !w.open(null); i++) {
    if (i >= 10) return "";
    await new Promise((r) => setTimeout(r, 30));
  }
  try {
    const mem = w.get(CF_UNICODETEXT);
    if (!mem) return "";
    const p = w.lock(mem);
    if (!p) return "";
    try {
      const units = Math.min(Number(w.size(mem)) / 2, MAX_CHARS);
      const text = Buffer.from(w.koffi.decode(p, "uint8_t", units * 2)).toString("utf16le");
      const end = text.indexOf("\0");
      return end < 0 ? text : text.slice(0, end);
    } finally { w.unlock(mem); }
  } finally { w.close(); }
}

// The PoE2 build in this text, or null: { code, xml }
export function buildIn(text) {
  const code = String(text ?? "").trim();
  if (code.length < 200 || code.length >= MAX_CHARS || !/^[A-Za-z0-9_\-+/=\s]+$/.test(code)) return null;
  try { return { code: code.replace(/\s+/g, ""), xml: decodeCode(code) }; } catch { return null; }
}

export async function clipboardBuild() {
  const found = buildIn(await readText());
  if (!found) throw new Error("The clipboard holds no PoE2 Path of Building code: copy it again, then retry.");
  return found;
}

// Collects each different PoB code copied from now on
export class Collector {
  constructor(read = readText, sequence = async () => (await win()).sequence()) { Object.assign(this, { read, sequence, found: [], timer: null, until: 0 }); }
  get active() { return this.timer !== null; }
  async start() {
    this.stop();
    this.found = [];
    this.until = Date.now() + COLLECT_MS;
    this.last = null; // a code copied just before counts too
    await this.look();
    this.timer = setInterval(() => { if (Date.now() > this.until) this.stop(); else this.look().catch(() => {}); }, 400);
    this.timer.unref?.();
  }
  async look() {
    if (this.busy) return;
    this.busy = true;
    try {
      const seq = await this.sequence();
      if (seq === this.last) return;
      this.last = seq;
      const b = buildIn(await this.read());
      if (b && !this.found.some((x) => x.code === b.code)) this.found.push(b);
    } finally { this.busy = false; }
  }
  stop() { if (this.timer) clearInterval(this.timer); this.timer = null; }
  // What was collected, and stops
  take() { this.stop(); const out = this.found; this.found = []; return out; }
}
