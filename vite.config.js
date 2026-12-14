import { execFile, execFileSync, spawn } from 'node:child_process';
import { randomUUID } from 'node:crypto';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { createInterface } from 'node:readline';
import { fileURLToPath } from 'node:url';
import { defineConfig } from 'vite';

const HERE = path.dirname(fileURLToPath(import.meta.url));
const LUT_ROOT = path.resolve(process.env.POCKET_LUT_DIR
  || '/Library/Application Support/Blackmagic Design/DaVinci Resolve/LUT');

// ---- LUT library ---------------------------------------------------------
// Every .cube under the LUT folder, grouped by folder. Folders you created come
// first, newest first; the ones Resolve installed follow in name order.
function lutLibrary() {
  const groups = new Map();
  const uid = process.getuid();
  const walk = (dir, parts) => {
    let entries;
    try { entries = fs.readdirSync(dir, { withFileTypes: true }); } catch { return; }
    for (const e of entries) {
      const full = path.join(dir, e.name);
      if (e.isDirectory()) { walk(full, [...parts, e.name]); continue; }
      if (!e.isFile() || path.extname(e.name).toLowerCase() !== '.cube') continue;
      const folder = parts.join(' / ') || 'LUT';
      if (!groups.has(folder)) {
        const mine = parts.length > 0 && fs.statSync(path.join(LUT_ROOT, parts[0])).uid === uid;
        groups.set(folder, { folder, mine, newest: 0, luts: [] });
      }
      const g = groups.get(folder);
      g.luts.push({ name: path.basename(e.name, path.extname(e.name)), path: [...parts, e.name].join('/') });
      g.newest = Math.max(g.newest, fs.statSync(full).mtimeMs);
    }
  };
  walk(LUT_ROOT, []);
  const out = [...groups.values()];
  for (const g of out) g.luts.sort((a, b) => a.name.localeCompare(b.name, undefined, { sensitivity: 'base' }));
  out.sort((a, b) => (b.mine - a.mine)
    || (a.mine ? b.newest - a.newest : 0)
    || a.folder.localeCompare(b.folder, undefined, { sensitivity: 'base' }));
  return out.map(({ folder, mine, luts }) => ({ folder, mine, luts }));
}

function lutFile(rel) {
  const target = path.resolve(LUT_ROOT, rel);
  const inside = target.startsWith(LUT_ROOT + path.sep);
  if (!inside || path.extname(target).toLowerCase() !== '.cube') return null;
  try { return fs.statSync(target).isFile() ? fs.readFileSync(target) : null; } catch { return null; }
}

// ---- Gimbal helper -------------------------------------------------------
// native/gimbal.c talks to the camera over USB. It is built on first use and
// kept running; each command line it is sent is answered with one JSON line.
const GIMBAL_SRC = path.join(HERE, 'native/gimbal.c');
const GIMBAL_BIN = path.join(HERE, 'native/gimbal');
let helper = null;
let waiting = [];

function startHelper() {
  if (helper) return helper;
  const stale = !fs.existsSync(GIMBAL_BIN) || fs.statSync(GIMBAL_BIN).mtimeMs < fs.statSync(GIMBAL_SRC).mtimeMs;
  if (stale) {
    execFileSync('clang', ['-O2', '-o', GIMBAL_BIN, GIMBAL_SRC, '-framework', 'IOKit', '-framework', 'CoreFoundation']);
  }
  const child = spawn(GIMBAL_BIN, [], { stdio: ['pipe', 'pipe', 'ignore'] });
  createInterface({ input: child.stdout }).on('line', (line) => waiting.shift()?.(line));
  const gone = () => {
    if (helper === child) helper = null;
    for (const resolve of waiting.splice(0)) resolve('{"ok":false}');
  };
  child.on('exit', gone);
  child.on('error', gone);
  child.stdin.on('error', () => {});
  helper = child;
  return child;
}

function gimbal(command) {
  return new Promise((resolve) => {
    try {
      const child = startHelper();
      waiting.push(resolve);
      child.stdin.write(command + '\n');
    } catch {
      resolve('{"ok":false}');
    }
  });
}

// ---- Recording -----------------------------------------------------------
// The page sends the recording a second at a time and it is appended here, so
// a long take never has to fit in the browser's memory.
const RECORD_DIR = path.join(os.homedir(), 'Movies', 'Pocket Monitor');
const recordings = new Map();

function recordStart(ext) {
  fs.mkdirSync(RECORD_DIR, { recursive: true });
  const d = new Date(), z = (n) => String(n).padStart(2, '0');
  const stamp = `${d.getFullYear()}-${z(d.getMonth() + 1)}-${z(d.getDate())}-${z(d.getHours())}${z(d.getMinutes())}${z(d.getSeconds())}`;
  const file = path.join(RECORD_DIR, `pocket-${stamp}.${ext}`);
  const id = randomUUID();
  recordings.set(id, { file, out: fs.createWriteStream(file) });
  return id;
}

function recordChunk(id, req) {
  const rec = recordings.get(id);
  if (!rec) return Promise.resolve(false);
  return new Promise((resolve) => {
    req.pipe(rec.out, { end: false });
    req.on('end', () => resolve(true));
    req.on('error', () => resolve(false));
  });
}

async function recordStop(id) {
  const rec = recordings.get(id);
  if (!rec) return null;
  recordings.delete(id);
  await new Promise((resolve) => rec.out.end(resolve));
  // Browsers write MP4 in fragments, which some editors refuse. If ffmpeg is
  // installed, rewrite it as an ordinary MP4 without re-encoding.
  if (rec.file.endsWith('.mp4')) {
    const tmp = rec.file.replace(/\.mp4$/, '.tmp.mp4');
    const ok = await new Promise((resolve) => execFile('ffmpeg',
      ['-y', '-v', 'error', '-i', rec.file, '-c', 'copy', '-movflags', '+faststart', tmp], (err) => resolve(!err)));
    if (ok) fs.renameSync(tmp, rec.file);
    else fs.rmSync(tmp, { force: true });
  }
  return rec.file.replace(os.homedir(), '~');
}

const num = (v) => typeof v === 'number' && Number.isFinite(v);

function readBody(req) {
  return new Promise((resolve) => {
    let data = '';
    req.on('data', (c) => { data += c; if (data.length > 1e4) req.destroy(); });
    req.on('end', () => { try { resolve(JSON.parse(data)); } catch { resolve(null); } });
    req.on('error', () => resolve(null));
  });
}

function pocketApi() {
  return {
    name: 'pocket-api',
    configureServer(server) {
      process.on('exit', () => helper?.kill());
      server.middlewares.use(async (req, res, next) => {
        const url = new URL(req.url, 'http://localhost');
        const send = (status, body, type) => {
          res.writeHead(status, { 'Content-Type': type, 'Cache-Control': 'no-store' });
          res.end(body);
        };
        if (url.pathname === '/luts') return send(200, JSON.stringify(lutLibrary()), 'application/json');
        if (url.pathname === '/lut') {
          const body = lutFile(url.searchParams.get('path') || '');
          return body ? send(200, body, 'text/plain; charset=utf-8') : send(404, 'Not found', 'text/plain');
        }
        // Only this page may move the camera or write files, not another site open in the browser.
        const origin = req.headers.origin;
        const local = !origin || /^http:\/\/(localhost|127\.0\.0\.1)(:\d+)?$/.test(origin);
        const type = req.headers['content-type'] || '';
        const trusted = req.method === 'POST' && local
          && (type.startsWith('application/json') || type.startsWith('application/octet-stream'));
        if (url.pathname.startsWith('/record/')) {
          if (!trusted) return send(403, '{"ok":false}', 'application/json');
          const id = url.searchParams.get('id');
          if (url.pathname === '/record/start') {
            const b = await readBody(req);
            const ext = b && b.ext === 'webm' ? 'webm' : 'mp4';
            return send(200, JSON.stringify({ ok: true, id: recordStart(ext) }), 'application/json');
          }
          if (url.pathname === '/record/chunk') {
            const ok = await recordChunk(id, req);
            return send(ok ? 200 : 404, JSON.stringify({ ok }), 'application/json');
          }
          if (url.pathname === '/record/stop') {
            const file = await recordStop(id);
            return send(file ? 200 : 404, JSON.stringify({ ok: Boolean(file), file }), 'application/json');
          }
          return send(404, '{"ok":false}', 'application/json');
        }
        if (url.pathname === '/gimbal') {
          if (req.method === 'GET') return send(200, await gimbal('get'), 'application/json');
          if (!trusted) return send(403, '{"ok":false}', 'application/json');
          const b = await readBody(req);
          let out = null;
          if (b && num(b.pan) && num(b.tilt)) out = await gimbal(`pt ${b.pan} ${b.tilt}`);
          if (b && num(b.zoom)) out = await gimbal(`zoom ${b.zoom}`);
          if (b && num(b.roll)) out = await gimbal(`roll ${b.roll}`);
          return send(200, out ?? await gimbal('get'), 'application/json');
        }
        next();
      });
    },
  };
}

export default defineConfig({
  plugins: [pocketApi()],
  server: { host: 'localhost', port: 8377, strictPort: true, open: true },
});
