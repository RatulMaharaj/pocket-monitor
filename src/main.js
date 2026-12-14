import './style.css';

const $ = (id) => document.getElementById(id);
const video = $('video'), overlay = $('overlay'), crop = $('crop');
const deviceSel = $('device'), qualitySel = $('quality'), guideSel = $('guide');
// Built for a Pocket 3 in Webcam mode. With no earlier choice to go on, a
// plugged-in camera is preferred to the Mac's own.
const BUILT_IN = /facetime|built-in|iphone|ipad|continuity|desk view|virtual|obs/i;
const isExternal = (label) => Boolean(label) && !BUILT_IN.test(label);

const saved = JSON.parse(localStorage.getItem('pocket-monitor') || '{}');
const state = Object.assign(
  { deviceId: '', quality: '1080', guide: '', thirds: false, centre: false, mirror: false, lut: true, hist: true, audio: true,
    prompter: false, pspeed: 40, psize: 34, follow: false, shotTimer: 0, clean: false, left: true, right: true, closed: [] }, saved);
const save = () => localStorage.setItem('pocket-monitor', JSON.stringify(state));

let stream = null;
let wakeLock = null;

function showMessage(title, body) {
  $('msgTitle').textContent = title;
  $('msgBody').textContent = body;
  $('message').classList.add('show');
}
function hideMessage() { $('message').classList.remove('show'); }

function stop() {
  recStop(); // a recording cannot outlive the picture it is recording
  if (stream) stream.getTracks().forEach((t) => t.stop());
  stream = null;
  video.srcObject = null;
}

// Two opens can overlap, for example when a camera appears while another is
// still starting. Only the most recent one is allowed to take the picture.
let openCount = 0;

async function open(deviceId) {
  stop();
  const mine = ++openCount;
  const h = Number(state.quality);
  const constraints = {
    audio: false, // monitoring only; the camera records its own sound
    video: {
      width: { ideal: Math.round(h * 16 / 9) },
      height: { ideal: h },
      frameRate: { ideal: 30 },
    },
  };
  if (deviceId) constraints.video.deviceId = { exact: deviceId };
  const opened = await navigator.mediaDevices.getUserMedia(constraints);
  if (mine !== openCount) { opened.getTracks().forEach((t) => t.stop()); return; }
  stream = opened;
  video.srcObject = stream;
  stream.getVideoTracks()[0].addEventListener('ended', () => {
    stop();
    showMessage('Camera disconnected', 'Plug the camera back in and put it in Webcam mode. The picture returns on its own.');
  });
  hideMessage();
}

async function listDevices() {
  const cams = (await navigator.mediaDevices.enumerateDevices()).filter((d) => d.kind === 'videoinput' && !/^Pocket Monitor\b/.test(d.label));
  deviceSel.innerHTML = '';
  cams.forEach((d, i) => {
    const o = document.createElement('option');
    o.value = d.deviceId;
    o.textContent = d.label || `Camera ${i + 1}`;
    deviceSel.appendChild(o);
  });
  return cams;
}

async function start() {
  if (!navigator.mediaDevices || !navigator.mediaDevices.getUserMedia) {
    showMessage('Camera access is unavailable', 'Open this page from http://localhost in Chrome, Edge or Safari.');
    return;
  }
  try {
    // First open asks for permission; device names are hidden until it is given.
    if (!stream) await open(state.deviceId).catch(() => open(''));
    if (!stream) return; // another camera took over while this one was opening
    const cams = await listDevices();
    const current = stream.getVideoTracks()[0].getSettings().deviceId;
    const remembered = cams.find((d) => d.deviceId === state.deviceId);
    const external = cams.find((d) => isExternal(d.label));
    // Never settle on a camera that is not in the list: that would be the app's own virtual camera.
    const fallback = cams.find((d) => d.deviceId === current) || cams[0] || { deviceId: current };
    const want = (remembered || external || fallback).deviceId;
    if (want && want !== current) await open(want);
    if (!stream) return;
    deviceSel.value = stream.getVideoTracks()[0].getSettings().deviceId || want;
    if (!remembered && !external && cams.length) {
      // Showing the Mac's own camera: say so rather than let it pass for the one being monitored.
      $('stats').dataset.note = 'no external camera found';
    } else {
      delete $('stats').dataset.note;
    }
    keepAwake();
    // The camera's microphone can only be matched once the camera itself is known.
    if (state.audio && !audioStream) openAudio();
  } catch (err) {
    stop();
    if (err.name === 'NotAllowedError') {
      showMessage('Camera permission needed', 'Allow camera access for this page in the browser, then try again.');
    } else if (err.name === 'NotFoundError' || err.name === 'OverconstrainedError') {
      showMessage('No camera found', 'Connect the camera by USB and put it in Webcam mode, then try again.');
    } else if (err.name === 'NotReadableError') {
      showMessage('Camera is busy', 'Another app is using the camera. Close it, then try again.');
    } else {
      showMessage('Could not open the camera', err.message || String(err));
    }
  }
}

async function keepAwake() {
  try {
    if ('wakeLock' in navigator && document.visibilityState === 'visible') {
      wakeLock = await navigator.wakeLock.request('screen');
    }
  } catch (_) { /* not critical */ }
}

// ---- Preview LUT -------------------------------------------------------
// The picture is redrawn through a 3D lookup table on a WebGL canvas. This
// changes only what is shown here; the camera's recording is untouched.
const glc = $('gl');
let gl = null, loopId = 0, toastTimer;
// Two LUTs can be chained, as in a grade: the conversion (for example D-Log M
// to Rec.709) runs first, then the look.
const SLOTS = {
  input: { unit: 1, key: 'lutIn', sel: $('lutInSel'), none: 'No conversion' },
  look: { unit: 2, key: 'lut', sel: $('lutSel'), none: 'No look LUT' },
};
const luts = { input: null, look: null };
let browseSlot = 'look';

function toast(msg) {
  const el = $('toast');
  el.textContent = msg;
  el.style.display = 'block';
  clearTimeout(toastTimer);
  toastTimer = setTimeout(() => { el.style.display = 'none'; }, 5000);
}

function parseCube(text) {
  let size = 0, lo = [0, 0, 0], hi = [1, 1, 1], data = null, n = 0;
  for (const raw of text.split(/\r?\n/)) {
    const line = raw.trim();
    if (!line || line[0] === '#') continue;
    const c = line.charCodeAt(0);
    const numeric = (c >= 48 && c <= 57) || c === 45 || c === 46 || c === 43;
    if (!numeric) {
      const parts = line.split(/\s+/);
      const key = parts[0].toUpperCase();
      if (key === 'LUT_1D_SIZE') throw new Error('This is a 1D LUT. Only 3D .cube LUTs are supported.');
      if (key === 'LUT_3D_SIZE') {
        size = parseInt(parts[1], 10);
        if (!(size >= 2 && size <= 129)) throw new Error('Unsupported LUT size.');
        data = new Float32Array(size * size * size * 3);
      } else if (key === 'DOMAIN_MIN') lo = parts.slice(1, 4).map(Number);
      else if (key === 'DOMAIN_MAX') hi = parts.slice(1, 4).map(Number);
      continue;
    }
    if (!data) throw new Error('The file has no LUT_3D_SIZE line.');
    const v = line.split(/\s+/);
    if (n + 3 > data.length) throw new Error('The file has more values than its size allows.');
    data[n++] = +v[0]; data[n++] = +v[1]; data[n++] = +v[2];
  }
  if (!data || n !== data.length || data.some(Number.isNaN)) throw new Error('The LUT file is incomplete or damaged.');
  return { size, lo, hi, data };
}

function initGL() {
  if (gl) return true;
  const g = glc.getContext('webgl2', { antialias: false, alpha: false });
  if (!g) return false;
  const shader = (type, src) => {
    const s = g.createShader(type);
    g.shaderSource(s, src); g.compileShader(s);
    if (!g.getShaderParameter(s, g.COMPILE_STATUS)) throw new Error(g.getShaderInfoLog(s));
    return s;
  };
  const prog = g.createProgram();
  g.attachShader(prog, shader(g.VERTEX_SHADER, `#version 300 es
    out vec2 uv;
    void main() {
      vec2 p = vec2(float((gl_VertexID << 1) & 2), float(gl_VertexID & 2));
      uv = vec2(p.x, 1.0 - p.y);
      gl_Position = vec4(p * 2.0 - 1.0, 0.0, 1.0);
    }`));
  g.attachShader(prog, shader(g.FRAGMENT_SHADER, `#version 300 es
    precision highp float;
    precision highp sampler3D;
    uniform sampler2D frame;
    uniform sampler3D lutA, lutB;
    uniform float sizeA, sizeB;
    uniform vec3 loA, hiA, loB, hiB;
    uniform bool useA, useB;
    in vec2 uv;
    out vec4 colour;
    vec3 look(sampler3D t, vec3 c, float n, vec3 lo, vec3 hi) {
      c = clamp((c - lo) / (hi - lo), 0.0, 1.0);
      return texture(t, c * (n - 1.0) / n + 0.5 / n).rgb;
    }
    void main() {
      vec3 c = texture(frame, uv).rgb;
      if (useA) c = look(lutA, c, sizeA, loA, hiA);
      if (useB) c = look(lutB, c, sizeB, loB, hiB);
      colour = vec4(c, 1.0);
    }`));
  g.linkProgram(prog);
  if (!g.getProgramParameter(prog, g.LINK_STATUS)) throw new Error(g.getProgramInfoLog(prog));
  g.useProgram(prog);
  g.bindVertexArray(g.createVertexArray());

  g.activeTexture(g.TEXTURE0);
  g.bindTexture(g.TEXTURE_2D, g.createTexture());
  for (const [k, v] of [[g.TEXTURE_MIN_FILTER, g.LINEAR], [g.TEXTURE_MAG_FILTER, g.LINEAR],
    [g.TEXTURE_WRAP_S, g.CLAMP_TO_EDGE], [g.TEXTURE_WRAP_T, g.CLAMP_TO_EDGE]]) g.texParameteri(g.TEXTURE_2D, k, v);
  g.uniform1i(g.getUniformLocation(prog, 'frame'), 0);
  g.u = {};
  for (const [slot, letter] of [['input', 'A'], ['look', 'B']]) {
    g.activeTexture(g.TEXTURE0 + SLOTS[slot].unit);
    g.bindTexture(g.TEXTURE_3D, g.createTexture());
    for (const [k, v] of [[g.TEXTURE_MIN_FILTER, g.LINEAR], [g.TEXTURE_MAG_FILTER, g.LINEAR],
      [g.TEXTURE_WRAP_S, g.CLAMP_TO_EDGE], [g.TEXTURE_WRAP_T, g.CLAMP_TO_EDGE], [g.TEXTURE_WRAP_R, g.CLAMP_TO_EDGE]]) g.texParameteri(g.TEXTURE_3D, k, v);
    g.uniform1i(g.getUniformLocation(prog, 'lut' + letter), SLOTS[slot].unit);
    g.u[slot] = {
      size: g.getUniformLocation(prog, 'size' + letter), lo: g.getUniformLocation(prog, 'lo' + letter),
      hi: g.getUniformLocation(prog, 'hi' + letter), use: g.getUniformLocation(prog, 'use' + letter),
    };
  }
  gl = g;
  return true;
}

// Returns true when the LUT is loaded and ready to show.
function applyLut(slot, name, text) {
  try {
    const lut = parseCube(text);
    if (!initGL()) throw new Error('This browser cannot show LUTs (WebGL 2 is unavailable).');
    const u = gl.u[slot];
    gl.activeTexture(gl.TEXTURE0 + SLOTS[slot].unit);
    // .cube files list red fastest, which is the order a 3D texture expects.
    gl.texImage3D(gl.TEXTURE_3D, 0, gl.RGB16F, lut.size, lut.size, lut.size, 0, gl.RGB, gl.FLOAT, lut.data);
    gl.uniform1f(u.size, lut.size);
    gl.uniform3fv(u.lo, lut.lo);
    gl.uniform3fv(u.hi, lut.hi);
    luts[slot] = { name, size: lut.size, path: '' };
    return true;
  } catch (err) {
    toast(`${name}: ${err.message}`);
    return false;
  }
}

const lutActive = () => Boolean(state.lut && gl && (luts.input || luts.look));
const lutNames = () => [luts.input, luts.look].filter(Boolean).map((l) => l.name).join(' + ');

function drawFrame() {
  if (video.readyState < 2 || !video.videoWidth) return;
  if (glc.width !== video.videoWidth || glc.height !== video.videoHeight) {
    glc.width = video.videoWidth; glc.height = video.videoHeight;
  }
  gl.viewport(0, 0, glc.width, glc.height);
  gl.activeTexture(gl.TEXTURE0);
  gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, gl.RGBA, gl.UNSIGNED_BYTE, video);
  gl.uniform1i(gl.u.input.use, luts.input ? 1 : 0);
  gl.uniform1i(gl.u.look.use, luts.look ? 1 : 0);
  gl.drawArrays(gl.TRIANGLES, 0, 3);
}

function startLoop() {
  const id = ++loopId;
  if (!lutActive()) return;
  const tick = () => {
    if (id !== loopId || !lutActive()) return;
    drawFrame();
    if (video.requestVideoFrameCallback) video.requestVideoFrameCallback(tick);
    else requestAnimationFrame(tick);
  };
  tick();
}

// The chosen LUT is kept in the browser so it is still there next time.
function store(mode, fn) {
  return new Promise((resolve, reject) => {
    const open = indexedDB.open('pocket-monitor', 1);
    open.onupgradeneeded = () => open.result.createObjectStore('kv');
    open.onerror = () => reject(open.error);
    open.onsuccess = () => {
      const tx = open.result.transaction('kv', mode);
      const q = fn(tx.objectStore('kv'));
      tx.oncomplete = () => resolve(q.result);
      tx.onerror = () => reject(tx.error);
    };
  });
}

async function loadLutFile(file, slot = browseSlot) {
  if (!file) return;
  if (!/\.cube$/i.test(file.name)) { toast('Choose a .cube LUT file.'); return; }
  useLut(slot, file.name.replace(/\.cube$/i, ''), await file.text(), '');
}

function useLut(slot, name, text, path) {
  if (!applyLut(slot, name, text)) { fillLutSelect(slot); return; }
  luts[slot].path = path;
  state.lut = true;
  render();
  store('readwrite', (s) => s.put({ name, text, path }, SLOTS[slot].key)).catch(() => {});
  toast(`${slot === 'input' ? 'Conversion' : 'Look'} LUT: ${name}`);
}

function clearLut(slot) {
  luts[slot] = null;
  store('readwrite', (s) => s.delete(SLOTS[slot].key)).catch(() => {});
  render();
}

// ---- LUT library -------------------------------------------------------
// The page lists DaVinci Resolve's LUT folder through the dev server (see
// vite.config.js). Both menus offer the same library.
const lutSel = SLOTS.look.sel;
let lutLibrary = [];

function fillLutSelect(slot) {
  const sel = SLOTS[slot].sel, cur = luts[slot];
  sel.innerHTML = '';
  const add = (parent, value, text) => {
    const o = document.createElement('option');
    o.value = value; o.textContent = text;
    parent.appendChild(o);
  };
  const inLibrary = cur && cur.path && lutLibrary.some((g) => g.luts.some((l) => l.path === cur.path));
  add(sel, '__none', SLOTS[slot].none);
  if (cur && !inLibrary) add(sel, '__file', cur.name);
  add(sel, '__browse', 'Load .cube file…');
  for (const g of lutLibrary) {
    const group = document.createElement('optgroup');
    group.label = g.folder;
    for (const l of g.luts) add(group, l.path, l.name);
    sel.appendChild(group);
  }
  sel.value = cur ? (inLibrary ? cur.path : '__file') : '__none';
}
const fillLutSelects = () => { for (const slot in SLOTS) fillLutSelect(slot); };

async function chooseLut(slot, path) {
  try {
    const res = await fetch('/lut?path=' + encodeURIComponent(path));
    if (!res.ok) throw new Error('not found');
    useLut(slot, path.split('/').pop().replace(/\.cube$/i, ''), await res.text(), path);
  } catch (_) {
    toast('Could not read that LUT.');
  }
  fillLutSelect(slot);
}

function stepLut(dir) {
  const paths = lutLibrary.flatMap((g) => g.luts.map((l) => l.path));
  if (!paths.length) return;
  const i = luts.look ? paths.indexOf(luts.look.path) : -1;
  chooseLut('look', paths[(i + dir + paths.length) % paths.length] || paths[0]);
}

// The app runs in two places. Started with `pnpm dev`, a local helper adds the
// Resolve LUT library, gimbal control and recording straight to disk. Opened
// as a hosted or installed web app there is no helper, and those parts fall
// back to what a browser can do alone. This settles which one we are in.
let helperFound;
const hasHelper = new Promise((resolve) => { helperFound = resolve; });

async function loadLibrary() {
  let found = false;
  try {
    const res = await fetch('/luts');
    const list = res.ok ? await res.json() : null;
    if (Array.isArray(list)) { lutLibrary = list; found = true; }
  } catch (_) { /* no helper: LUTs are loaded from files instead */ }
  helperFound(found);
  fillLutSelects();
}

for (const slot in SLOTS) {
  const sel = SLOTS[slot].sel;
  sel.addEventListener('change', () => {
    const v = sel.value;
    if (v === '__none') clearLut(slot);
    else if (v === '__browse') { browseSlot = slot; fillLutSelect(slot); $('lutFile').click(); }
    else if (v !== '__file') chooseLut(slot, v);
  });
}

// ---- App overlays ------------------------------------------------------
// Stand-ins for the buttons and text TikTok and Instagram draw over a 9:16
// video, with the area they leave clear. Figures are percentages of the frame
// and follow commonly published safe-zone guides; the apps do not fix them and
// they shift a little with phone model and caption length.
const SOCIAL = {
  tiktok: {
    name: 'TikTok',
    safe: { top: 6.8, right: 11.1, bottom: 25, left: 5.6 },
    ui: [
      // top tabs
      { x: 31, y: 4.2, w: 16, h: 1, r: 1, dim: true }, { x: 53, y: 4.2, w: 16, h: 1, r: 1 },
      { x: 89, y: 3.6, d: 6 },
      // right column: profile, like, comment, save, share, sound
      { x: 86, y: 44, d: 11 }, { x: 87, y: 53, d: 9 }, { x: 87, y: 60.5, d: 9 },
      { x: 87, y: 68, d: 9 }, { x: 87, y: 75.5, d: 9 }, { x: 86.5, y: 84, d: 10, dim: true },
      // name, caption, sound
      { x: 4, y: 78.5, w: 30, h: 1.3, r: 1 }, { x: 4, y: 81.5, w: 66, h: 1, r: 1, dim: true },
      { x: 4, y: 83.7, w: 52, h: 1, r: 1, dim: true }, { x: 4, y: 86.6, w: 40, h: 1, r: 1, dim: true },
      // tab bar
      { x: 8, y: 94, d: 7, dim: true }, { x: 27, y: 94, d: 7, dim: true }, { x: 44, y: 93.6, w: 12, h: 4.2, r: 30 },
      { x: 66, y: 94, d: 7, dim: true }, { x: 85, y: 94, d: 7, dim: true },
    ],
  },
  reels: {
    name: 'Instagram Reels',
    safe: { top: 11.5, right: 12, bottom: 21.9, left: 3.2 },
    ui: [
      // title and camera
      { x: 4, y: 5.2, w: 20, h: 1.6, r: 1 }, { x: 88, y: 4.6, d: 7 },
      // right column: like, comment, share, more, audio
      { x: 87.5, y: 58, d: 8.5 }, { x: 87.5, y: 65.5, d: 8.5 }, { x: 87.5, y: 73, d: 8.5 },
      { x: 89, y: 80.5, w: 5.5, h: 0.9, r: 1, dim: true }, { x: 87.5, y: 84.6, w: 8.5, h: 4.8, r: 18, dim: true },
      // profile, name, follow, caption, audio
      { x: 4, y: 80.6, d: 8 }, { x: 14.5, y: 82.1, w: 24, h: 1.2, r: 1 }, { x: 41.5, y: 81.4, w: 15, h: 2.6, r: 30, dim: true },
      { x: 4, y: 86.6, w: 62, h: 1, r: 1, dim: true }, { x: 4, y: 89.4, w: 36, h: 1, r: 1, dim: true },
      // tab bar
      { x: 7, y: 94.4, d: 6.5, dim: true }, { x: 27, y: 94.4, d: 6.5, dim: true }, { x: 46.7, y: 94.4, d: 6.5, dim: true },
      { x: 66.5, y: 94.4, d: 6.5 }, { x: 86.5, y: 94.4, d: 6.5, dim: true },
    ],
  },
};

// Your own overlay: any picture with a transparent background, such as a
// platform's published safe-zone template or a screenshot you have cut out.
let overlayImg = null; // { url, ratio }
async function setOverlayImage(blob, keep) {
  const url = URL.createObjectURL(blob);
  const img = new Image();
  img.src = url;
  try { await img.decode(); } catch (_) { toast('That file is not a picture the browser can show.'); return; }
  overlayImg = { url, ratio: img.naturalWidth / img.naturalHeight };
  if (keep) {
    store('readwrite', (s) => s.put(blob, 'overlayImg')).catch(() => {});
    state.guide = 'image';
  }
  render();
}

let socialShown = null;
function buildSocial(key) {
  const id = key === 'image' ? 'image:' + overlayImg.url : key;
  if (id === socialShown) return;
  socialShown = id;
  const host = $('social');
  host.innerHTML = '';
  const spec = SOCIAL[key];
  host.style.display = key ? 'block' : 'none';
  if (key === 'image') {
    const img = document.createElement('img');
    img.src = overlayImg.url; img.alt = '';
    host.appendChild(img);
    return;
  }
  if (!spec) return;
  const div = (cls, css) => {
    const el = document.createElement('div');
    el.className = cls;
    Object.assign(el.style, css);
    host.appendChild(el);
    return el;
  };
  const s = spec.safe;
  div('zone', { left: 0, right: 0, top: 0, height: s.top + '%' });
  div('zone', { left: 0, right: 0, bottom: 0, height: s.bottom + '%' });
  div('zone', { left: 0, width: s.left + '%', top: s.top + '%', bottom: s.bottom + '%' });
  div('zone', { right: 0, width: s.right + '%', top: s.top + '%', bottom: s.bottom + '%' });
  div('safe', { top: s.top + '%', right: s.right + '%', bottom: s.bottom + '%', left: s.left + '%' });
  for (const u of spec.ui) {
    // d is a circle's diameter as a share of the frame width
    const css = { left: u.x + '%', top: u.y + '%' };
    if (u.d) Object.assign(css, { width: u.d + '%', aspectRatio: '1', borderRadius: '50%' });
    else Object.assign(css, { width: u.w + '%', height: u.h + '%', borderRadius: u.r + 'px' });
    div('ui' + (u.dim ? ' dim' : ''), css);
  }
  div('label', { top: `calc(${s.top}% + 6px)` }).textContent = `${spec.name} safe area`;
}

// Place the overlay over the visible picture and size the crop guide inside it.
function layout() {
  const vw = video.videoWidth, vh = video.videoHeight;
  if (!vw || !vh) return;
  const sw = $('stage').clientWidth, sh = $('stage').clientHeight;
  const scale = Math.min(sw / vw, sh / vh);
  let w = vw * scale, left = (sw - w) / 2;
  const h = vh * scale;
  // Shooting vertically, the camera sends a 9:16 picture inside a 16:9 frame
  // with black sides. Guides then follow the picture, not the frame.
  if (vertical) { const pw = h * 9 / 16; left += (w - pw) / 2; w = pw; }
  overlay.style.width = w + 'px';
  overlay.style.height = h + 'px';
  overlay.style.left = left + 'px';
  overlay.style.top = (sh - h) / 2 + 'px';

  const g = state.guide;
  const image = g === 'image' && overlayImg;
  const ratio = SOCIAL[g] ? 9 / 16 : image ? overlayImg.ratio : Number(g) || 0;
  buildSocial(SOCIAL[g] || image ? g : null);
  if (ratio) {
    let cw = h * ratio, ch = h;
    if (cw > w) { cw = w; ch = w / ratio; }
    crop.style.width = cw + 'px';
    crop.style.height = ch + 'px';
    crop.style.left = (w - cw) / 2 + 'px';
    crop.style.top = (h - ch) / 2 + 'px';
    crop.style.display = 'block';
  } else {
    crop.style.display = 'none';
  }
}

function render() {
  $('thirds').style.display = state.thirds ? 'block' : 'none';
  $('centre').style.display = state.centre ? 'block' : 'none';
  video.classList.toggle('mirror', state.mirror);
  glc.classList.toggle('mirror', state.mirror);
  const lutOn = lutActive();
  glc.style.display = lutOn ? 'block' : 'none';
  video.style.visibility = lutOn ? 'hidden' : 'visible';
  $('btnLut').setAttribute('aria-pressed', lutOn);
  if (lutSel.options.length) fillLutSelects();
  $('btnLut').title = lutNames() ? `${lutNames()}: preview on or off (L)` : 'Load a .cube LUT (L)';
  $('btnHist').setAttribute('aria-pressed', state.hist);
  $('btnAudio').setAttribute('aria-pressed', state.audio);
  renderPrompter();
  $('hist').style.display = state.hist ? 'block' : 'none';
  $('meter').style.display = state.audio ? 'block' : 'none';
  $('scopes').style.display = state.hist || state.audio ? 'flex' : 'none';
  startLoop();
  $('btnThirds').setAttribute('aria-pressed', state.thirds);
  $('btnCentre').setAttribute('aria-pressed', state.centre);
  $('btnMirror').setAttribute('aria-pressed', state.mirror);
  document.body.classList.toggle('clean', Boolean(state.clean));
  document.body.classList.toggle('no-left', !state.left);
  document.body.classList.toggle('no-right', !state.right);
  $('btnLeft').setAttribute('aria-pressed', Boolean(state.left));
  $('btnRight').setAttribute('aria-pressed', Boolean(state.right));
  for (const sec of document.querySelectorAll('.panel section')) {
    const shut = state.closed.includes(sec.dataset.key);
    sec.classList.toggle('closed', shut);
    sec.querySelector('h2').setAttribute('aria-expanded', !shut);
  }
  qualitySel.value = state.quality;
  $('shotTimer').value = String(state.shotTimer || 0);
  guideSel.value = state.guide;
  layout();
  save();
}

function toggle(key) { state[key] = !state[key]; render(); }
function toggleLut() {
  if (!luts.input && !luts.look) { browseSlot = 'look'; $('lutFile').click(); return; }
  toggle('lut');
}

// Saves the current frame at full resolution, with the LUT if it is showing.
// Guides and mirroring are viewing aids and are left out.
function grabFrame() {
  if (!stream || video.readyState < 2 || !video.videoWidth) return Promise.resolve(null);
  const c = document.createElement('canvas');
  c.width = video.videoWidth; c.height = video.videoHeight;
  let source = video;
  if (lutActive()) { drawFrame(); source = glc; }
  c.getContext('2d').drawImage(source, 0, 0, c.width, c.height);
  return new Promise((resolve) => c.toBlob(resolve, 'image/png'));
}

function fileName(ext) {
  const d = new Date(), z = (n) => String(n).padStart(2, '0');
  return `pocket-${d.getFullYear()}-${z(d.getMonth() + 1)}-${z(d.getDate())}-${z(d.getHours())}${z(d.getMinutes())}${z(d.getSeconds())}.${ext}`;
}
function download(blob, name) {
  // Inside the Mac app the file is handed to the app, which writes it to Downloads.
  if (window.pocketNative) {
    fetch('/save?name=' + encodeURIComponent(name), {
      method: 'POST', headers: { 'Content-Type': 'application/octet-stream' }, body: blob,
    }).catch(() => {});
    return;
  }
  const a = document.createElement('a');
  a.href = URL.createObjectURL(blob);
  a.download = name;
  a.click();
  setTimeout(() => URL.revokeObjectURL(a.href), 10000);
}

// Screenshot button: straight away, or after the chosen countdown so you can
// get into the picture. Pressing it again, or Escape, calls the countdown off.
let shotCountdown = null;
function cancelShot() {
  if (!shotCountdown) return false;
  clearInterval(shotCountdown);
  shotCountdown = null;
  $('countdown').classList.remove('show');
  $('btnShot').textContent = 'Screenshot';
  return true;
}
function takeShot() {
  if (cancelShot()) return;
  let left = Number(state.shotTimer) || 0;
  if (!left) { screenshot(); return; }
  if (!stream) { toast('No picture to capture yet.'); return; }
  const show = () => { $('countdown').textContent = left; };
  show();
  $('countdown').classList.add('show');
  $('btnShot').textContent = 'Cancel';
  shotCountdown = setInterval(() => {
    left--;
    if (left > 0) { show(); return; }
    cancelShot();
    screenshot();
  }, 1000);
}

async function screenshot() {
  const blob = await grabFrame();
  if (!blob) { toast('No picture to capture yet.'); return; }
  const name = fileName('png');
  download(blob, name);
  toast(`Saved ${name} to Downloads`);
}

// Hide controls: the picture alone, with one button to bring them back.
function toggleClean() { state.clean = !state.clean; render(); }
$('btnClean').addEventListener('click', toggleClean);
$('btnShow').addEventListener('click', toggleClean);
// Each side panel can be put away, and each group folds under its heading.
function togglePanel(side) { state[side] = !state[side]; render(); }
$('btnLeft').addEventListener('click', () => togglePanel('left'));
$('btnRight').addEventListener('click', () => togglePanel('right'));
for (const head of document.querySelectorAll('.panel section h2')) {
  head.tabIndex = 0;
  head.setAttribute('role', 'button');
  const fold = () => {
    const key = head.parentElement.dataset.key;
    state.closed = state.closed.includes(key) ? state.closed.filter((k) => k !== key) : [...state.closed, key];
    render();
  };
  head.addEventListener('click', fold);
  head.addEventListener('keydown', (e) => { if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); e.stopPropagation(); fold(); } });
}

function fullscreen() {
  // Inside the Mac app, the app's own window goes full screen.
  if (window.pocketNative) { window.webkit.messageHandlers.pocket.postMessage({ type: 'fullscreen' }); return; }
  if (document.fullscreenElement) document.exitFullscreen();
  else document.documentElement.requestFullscreen().catch(() => {});
}

// What the browser is actually receiving, which can be less than what was asked for.
setInterval(() => {
  const el = $('stats');
  if (!stream) { el.textContent = ''; el.style.display = 'none'; return; }
  const s = stream.getVideoTracks()[0].getSettings();
  const parts = [`${video.videoWidth}×${video.videoHeight}`];
  if (s.frameRate) parts.push(`${Math.round(s.frameRate)} fps`);
  if (lutActive()) parts.push(`LUT ${lutNames()}`);
  if (vertical) parts.push('vertical');
  if (el.dataset.note) parts.push(el.dataset.note);
  el.textContent = parts.join(' · ');
  el.style.display = 'block';
}, 1000);

deviceSel.addEventListener('change', async () => {
  state.deviceId = deviceSel.value; save();
  await open(state.deviceId).catch(start);
  delete $('stats').dataset.note;
});
qualitySel.addEventListener('change', async () => {
  state.quality = qualitySel.value; save();
  await open(deviceSel.value).catch(start);
});
guideSel.addEventListener('change', () => {
  const v = guideSel.value;
  if (v === '__img' || (v === 'image' && !overlayImg)) { guideSel.value = state.guide; $('imgFile').click(); return; }
  state.guide = v;
  render();
});
$('imgFile').addEventListener('change', (e) => { if (e.target.files[0]) setOverlayImage(e.target.files[0], true); e.target.value = ''; });
$('btnHist').addEventListener('click', () => toggle('hist'));
$('btnAudio').addEventListener('click', toggleAudio);
$('btnRec').addEventListener('click', toggleRec);
$('btnPrompter').addEventListener('click', togglePrompter);
$('btnThirds').addEventListener('click', () => toggle('thirds'));
$('btnCentre').addEventListener('click', () => toggle('centre'));
$('btnMirror').addEventListener('click', () => toggle('mirror'));
$('btnLut').addEventListener('click', toggleLut);
$('lutFile').addEventListener('change', (e) => { loadLutFile(e.target.files[0]); e.target.value = ''; });
document.addEventListener('dragover', (e) => { e.preventDefault(); document.body.classList.add('drop'); });
document.addEventListener('dragleave', () => document.body.classList.remove('drop'));
document.addEventListener('drop', (e) => {
  e.preventDefault();
  document.body.classList.remove('drop');
  const file = e.dataTransfer.files[0];
  if (file && file.type.startsWith('image/')) setOverlayImage(file, true);
  else loadLutFile(file, 'look');
});
$('btnShot').addEventListener('click', takeShot);
$('shotTimer').addEventListener('change', () => { state.shotTimer = Number($('shotTimer').value); cancelShot(); save(); });
$('btnFull').addEventListener('click', fullscreen);
$('retry').addEventListener('click', start);
$('stage').addEventListener('dblclick', fullscreen);
video.addEventListener('loadedmetadata', () => { layout(); startLoop(); });
video.addEventListener('resize', layout);
window.addEventListener('resize', layout);
// The picture's own area changes size when the controls are hidden or shown.
new ResizeObserver(() => { layout(); if (state.prompter) placePrompt(); }).observe($('stage'));

document.addEventListener('keydown', (e) => {
  if (e.metaKey || e.ctrlKey || e.altKey || /^(SELECT|TEXTAREA|INPUT)$/.test(e.target.tagName)) return;
  const k = e.key.toLowerCase();
  if (k === 'f') fullscreen();
  else if (k === 'tab') { e.preventDefault(); toggleClean(); }
  else if (k === '1') togglePanel('left');
  else if (k === '2') togglePanel('right');
  else if (k === 'g') toggle('thirds');
  else if (k === 'x') toggle('centre');
  else if (k === 'm') toggle('mirror');
  else if (k === 'l') toggleLut();
  else if (k === 's') takeShot();
  else if (k === 'escape') cancelShot();
  else if (k === 'h') toggle('hist');
  else if (k === 'a') toggleAudio();
  else if (k === 'r') toggleRec();
  else if (k === 'p') togglePrompter();
  else if (k === ' ' && state.prompter) { e.preventDefault(); promptPlay(!prompt.playing); }
  else if (k === ']') stepLut(1);
  else if (k === '[') stepLut(-1);
  else if (k === 'c') {
    const opts = [...guideSel.options].map((o) => o.value)
      .filter((v) => v !== '__img' && (v !== 'image' || overlayImg));
    state.guide = opts[(opts.indexOf(state.guide) + 1) % opts.length];
    render();
  }
});

// Camera plugged in or switched to Webcam mode after the page loaded.
navigator.mediaDevices?.addEventListener('devicechange', () => {
  const live = stream && stream.getVideoTracks()[0].readyState === 'live';
  const onExternal = live && isExternal(stream.getVideoTracks()[0].label);
  if (!onExternal) { if (!live) stop(); start(); } else listDevices().then(() => {
    deviceSel.value = stream.getVideoTracks()[0].getSettings().deviceId;
  });
});
document.addEventListener('visibilitychange', () => {
  if (document.visibilityState === 'visible' && stream) keepAwake();
});

// ---- Histogram and picture shape ---------------------------------------
// A small copy of each frame is read a few times a second. It feeds the
// histogram and spots when the camera is sending a vertical picture.
const sample = document.createElement('canvas');
sample.width = 256; sample.height = 144;
const sctx = sample.getContext('2d', { willReadFrequently: true });
const hctx = $('hist').getContext('2d');
let vertical = false, verticalVotes = 0, analyseCount = 0;

function analyse() {
  analyseCount++;
  if (!state.hist && analyseCount % 5) return; // shape alone needs checking less often
  if (!stream || video.readyState < 2 || !video.videoWidth || document.hidden) return;
  const W = sample.width, H = sample.height;
  sctx.drawImage(video, 0, 0, W, H);
  const px = sctx.getImageData(0, 0, W, H).data;

  // Vertical: both sides black from top to bottom while the middle is not.
  let side = 0, mid = 0;
  for (let y = 0; y < H; y += 4) {
    for (let x = 0; x < W; x += 2) {
      const i = (y * W + x) * 4;
      const m = Math.max(px[i], px[i + 1], px[i + 2]);
      if (x < 76 || x >= 180) { if (m > side) side = m; } else if (x >= 90 && x < 166 && m > mid) mid = m;
    }
  }
  const looksVertical = side <= 12 && mid > 24;
  if (looksVertical === vertical) verticalVotes = 0;
  else if (++verticalVotes >= 4) { vertical = looksVertical; verticalVotes = 0; layout(); }

  if (!state.hist) return;
  const x0 = vertical ? 88 : 0, x1 = vertical ? 168 : W; // leave the black sides out
  const bins = [new Uint32Array(256), new Uint32Array(256), new Uint32Array(256), new Uint32Array(256)];
  for (let y = 0; y < H; y++) {
    for (let x = x0; x < x1; x++) {
      const i = (y * W + x) * 4;
      bins[0][px[i]]++; bins[1][px[i + 1]]++; bins[2][px[i + 2]]++;
      bins[3][Math.round(0.2126 * px[i] + 0.7152 * px[i + 1] + 0.0722 * px[i + 2])]++;
    }
  }
  const total = (x1 - x0) * H;
  let peak = 1;
  for (const b of bins) for (let v = 2; v < 254; v++) if (b[v] > peak) peak = b[v];
  const cw = 256, ch = 100;
  hctx.clearRect(0, 0, cw, ch);
  const trace = (b) => {
    hctx.beginPath();
    hctx.moveTo(0, ch);
    for (let v = 0; v < 256; v++) hctx.lineTo(v + 0.5, ch - Math.min(1, b[v] / peak) * (ch - 4));
    hctx.lineTo(cw, ch);
  };
  hctx.globalCompositeOperation = 'lighter';
  for (const [b, colour] of [[bins[0], 'rgba(235,60,60,.75)'], [bins[1], 'rgba(60,200,80,.75)'], [bins[2], 'rgba(70,110,255,.75)']]) {
    trace(b); hctx.fillStyle = colour; hctx.fill();
  }
  hctx.globalCompositeOperation = 'source-over';
  trace(bins[3]); hctx.strokeStyle = 'rgba(255,255,255,.9)'; hctx.lineWidth = 1; hctx.stroke();
  // Edge marks: more than half a percent of the picture is fully black or fully white.
  if ((bins[3][0] + bins[3][1]) / total > 0.005) { hctx.fillStyle = '#5aa0ff'; hctx.fillRect(0, 0, 3, ch); }
  if ((bins[3][254] + bins[3][255]) / total > 0.005) { hctx.fillStyle = '#ff5050'; hctx.fillRect(cw - 3, 0, 3, ch); }
}
setInterval(analyse, 100);

// ---- Mic levels --------------------------------------------------------
// Meters the sound the camera sends over USB. Nothing is played back, so
// there is no feedback.
const mctx = $('meterCanvas').getContext('2d');
let audioStream = null, audioCtx = null, analysers = [], held_dB = [], metering = false;
const setMeterNote = (text) => { $('meterNote').textContent = text; };

async function findCameraMic() {
  const devs = await navigator.mediaDevices.enumerateDevices();
  const mics = devs.filter((d) => d.kind === 'audioinput' && d.deviceId !== 'default' && d.deviceId !== 'communications');
  const showing = (stream && stream.getVideoTracks()[0] && stream.getVideoTracks()[0].getSettings().deviceId) || deviceSel.value;
  const cam = devs.find((d) => d.kind === 'videoinput' && d.deviceId === showing);
  // The microphone that belongs to the chosen camera; failing that, one with the same name.
  const key = cam && cam.label ? cam.label.replace(/\s*\(.*$/, '').toLowerCase() : '';
  return (cam && cam.groupId && mics.find((d) => d.groupId === cam.groupId))
    || (key && mics.find((d) => d.label.toLowerCase().includes(key))) || null;
}

function closeAudio() {
  if (audioStream) audioStream.getTracks().forEach((t) => t.stop());
  if (audioCtx) audioCtx.close().catch(() => {});
  audioStream = null; audioCtx = null; analysers = [];
}

async function openAudio() {
  closeAudio();
  try {
    let mic = await findCameraMic();
    if (!mic) {
      // Microphone names stay hidden until access has been given once.
      // Look again while that access is still open: some browsers hide the list once it closes.
      const probe = await navigator.mediaDevices.getUserMedia({ audio: true });
      mic = await findCameraMic().catch(() => null);
      probe.getTracks().forEach((t) => t.stop());
    }
    if (!mic) { setMeterNote("The camera's microphone was not found."); return false; }
    audioStream = await navigator.mediaDevices.getUserMedia({
      audio: { deviceId: { exact: mic.deviceId }, echoCancellation: false, noiseSuppression: false, autoGainControl: false },
    });
    const track = audioStream.getAudioTracks()[0];
    track.addEventListener('ended', () => { closeAudio(); setMeterNote("The camera's microphone disconnected."); });
    audioCtx = new AudioContext();
    const source = audioCtx.createMediaStreamSource(audioStream);
    const channels = Math.min(2, track.getSettings().channelCount || 2);
    const splitter = audioCtx.createChannelSplitter(channels);
    source.connect(splitter);
    analysers = Array.from({ length: channels }, (_, i) => {
      const a = audioCtx.createAnalyser();
      a.fftSize = 2048;
      splitter.connect(a, i);
      return a;
    });
    held_dB = analysers.map(() => ({ db: -Infinity, at: 0 }));
    setMeterNote('');
    if (!metering) { metering = true; requestAnimationFrame(drawMeter); }
    return true;
  } catch (err) {
    closeAudio();
    setMeterNote(err.name === 'NotAllowedError' ? 'Allow microphone access to see levels.' : "Could not open the camera's microphone.");
    return false;
  }
}

const meterBuf = new Float32Array(2048);
function drawMeter(now) {
  if (!analysers.length || !state.audio) { metering = false; mctx.clearRect(0, 0, 256, 30); return; }
  const FLOOR = -60, W = 216;
  const xOf = (db) => Math.max(0, Math.min(1, (db - FLOOR) / -FLOOR)) * W;
  mctx.clearRect(0, 0, 256, 30);
  analysers.forEach((a, i) => {
    a.getFloatTimeDomainData(meterBuf);
    let peak = 0;
    for (let k = 0; k < meterBuf.length; k++) { const v = Math.abs(meterBuf[k]); if (v > peak) peak = v; }
    const db = peak > 0 ? 20 * Math.log10(peak) : -Infinity;
    const h = held_dB[i];
    if (db >= h.db || now - h.at > 1500) { h.db = db; h.at = now; }
    const y = analysers.length === 1 ? 9 : 2 + i * 15, bh = 11;
    mctx.fillStyle = 'rgba(255,255,255,.1)';
    mctx.fillRect(0, y, W, bh);
    // green up to -12 dB, amber to -3 dB, red above
    const x = xOf(db);
    for (const [from, to, colour] of [[FLOOR, -12, '#48c774'], [-12, -3, '#ffd84a'], [-3, 0, '#ff5050']]) {
      const a0 = xOf(from), a1 = Math.min(x, xOf(to));
      if (a1 > a0) { mctx.fillStyle = colour; mctx.fillRect(a0, y, a1 - a0, bh); }
    }
    if (h.db > FLOOR) { mctx.fillStyle = h.db > -3 ? '#ff5050' : '#fff'; mctx.fillRect(xOf(h.db) - 1, y, 2, bh); }
    mctx.fillStyle = '#c8c8cf';
    mctx.font = '10px -apple-system, sans-serif';
    mctx.textAlign = 'right';
    mctx.textBaseline = 'middle';
    mctx.fillText(h.db > FLOOR ? h.db.toFixed(0) + ' dB' : '-∞', 256, y + bh / 2 + 0.5);
  });
  requestAnimationFrame(drawMeter);
}

function toggleAudio() {
  state.audio = !state.audio;
  render();
  if (state.audio) openAudio();
  else if (!recorder && !recog) closeAudio();
}
// Browsers may keep audio paused until the page has been clicked or typed in.
for (const ev of ['pointerdown', 'keydown']) document.addEventListener(ev, () => { if (audioCtx && audioCtx.state === 'suspended') audioCtx.resume(); });
navigator.mediaDevices?.addEventListener('devicechange', () => { if (state.audio && !audioStream) openAudio(); });

// ---- Recording to the Mac ----------------------------------------------
// Records the incoming feed, without LUT or guides, and with the camera's
// sound when its microphone is available. The dev server writes the file
// into ~/Movies/Pocket Monitor as it arrives, so long takes do not fill memory.
// Without the dev server, the browser asks where to save and writes there.
// This is a copy of the preview feed, separate from the camera's own recording.
let recorder = null, recStarted = 0;
const postJson = (url, body) => fetch(url, {
  method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body || {}),
}).then((r) => r.json()).catch(() => null);

function recordingType() {
  if (!window.MediaRecorder) return '';
  return ['video/mp4;codecs=avc1.640033,mp4a.40.2', 'video/mp4;codecs=avc1,mp4a.40.2', 'video/mp4',
    'video/webm;codecs=h264,opus', 'video/webm'].find((t) => MediaRecorder.isTypeSupported(t)) || '';
}

const INCOMPLETE = 'The recording may be incomplete: part of it could not be written.';

// Where a recording is written. Each returns { write(blob), close() -> message }.
async function openSink(type, ext) {
  const name = fileName(ext);
  if (await hasHelper) {
    const begun = await postJson('/record/start', { ext });
    if (begun && begun.ok) {
      let failed = false;
      return {
        write: (blob) => fetch('/record/chunk?id=' + begun.id, {
          method: 'POST', headers: { 'Content-Type': 'application/octet-stream' }, body: blob,
        }).then((r) => { if (!r.ok) failed = true; }).catch(() => { failed = true; }),
        close: async () => {
          const done = await postJson('/record/stop?id=' + begun.id);
          return done && done.ok && !failed ? `Saved ${done.file}` : INCOMPLETE;
        },
      };
    }
  }
  // No helper: ask where to save and write to that file as the take runs.
  if (window.showSaveFilePicker) {
    try {
      const handle = await window.showSaveFilePicker({
        suggestedName: name, types: [{ description: 'Video', accept: { [type.split(';')[0]]: ['.' + ext] } }],
      });
      const out = await handle.createWritable();
      let failed = false;
      return {
        write: (blob) => out.write(blob).catch(() => { failed = true; }),
        close: async () => { await out.close().catch(() => { failed = true; }); return failed ? INCOMPLETE : `Saved ${handle.name}`; },
      };
    } catch (err) {
      if (err.name === 'AbortError') return null; // the save box was cancelled
    }
  }
  // Last resort: hold the take in memory and download it at the end.
  const parts = [];
  return {
    write: async (blob) => { parts.push(blob); },
    close: async () => { download(new Blob(parts, { type: type.split(';')[0] }), name); return `Saved ${name} to Downloads`; },
  };
}

// A second press while a recording is still getting going is ignored, so one
// press never leaves two files behind.
let recStarting = false;
async function recStart() {
  if (recStarting) return;
  recStarting = true;
  try { await recBegin(); } finally { recStarting = false; }
}

async function recBegin() {
  if (recorder || !stream) return;
  const type = recordingType();
  if (!type) { toast('This browser cannot record video.'); return; }
  const sink = await openSink(type, type.startsWith('video/mp4') ? 'mp4' : 'webm');
  if (!sink || !stream || recorder) return;
  if (!audioStream) await openAudio();
  if (!stream || recorder) return;
  const tracks = [stream.getVideoTracks()[0], ...(audioStream ? audioStream.getAudioTracks() : [])];
  const h = video.videoHeight;
  const rec = new MediaRecorder(new MediaStream(tracks), {
    mimeType: type, videoBitsPerSecond: h >= 2160 ? 60e6 : h >= 1080 ? 24e6 : 12e6, audioBitsPerSecond: 256000,
  });
  let chain = Promise.resolve();
  rec.ondataavailable = (e) => { if (e.data.size) chain = chain.then(() => sink.write(e.data)); };
  rec.onstop = async () => {
    await chain;
    toast(await sink.close());
    if (!state.audio && !recorder && !recog) closeAudio();
  };
  rec.start(1000);
  recorder = rec;
  recStarted = Date.now();
  showRec();
  if (!audioStream) toast('Recording without sound: the camera microphone is not available.');
}

function recStop() {
  if (!recorder) return;
  const rec = recorder;
  recorder = null;
  if (rec.state !== 'inactive') rec.stop();
  showRec();
}
function toggleRec() { if (recorder) recStop(); else if (!recStarting) recStart(); }

function showRec() {
  const on = Boolean(recorder);
  document.body.classList.toggle('recording', on);
  $('btnRec').classList.toggle('on', on);
  if (!on) { $('btnRec').textContent = 'Record'; return; }
  const s = Math.floor((Date.now() - recStarted) / 1000);
  const clock = `${String(Math.floor(s / 60)).padStart(2, '0')}:${String(s % 60).padStart(2, '0')}`;
  $('btnRec').textContent = `Stop ${clock}`;
  $('rec').textContent = `● REC ${clock} · to this Mac`;
}
setInterval(showRec, 500);
// Closing the tab mid-take would lose the end of the file.
window.addEventListener('beforeunload', (e) => { if (recorder) e.preventDefault(); });

// ---- Teleprompter ------------------------------------------------------
// Shows a script over the top of the screen. It scrolls at a fixed speed, or,
// with Follow voice, keeps pace with what is heard through speech recognition.
// It is a viewing aid only: it never appears in screenshots or recordings.
const SCRIPT_KEY = 'pocket-monitor-script';
const Recognition = window.SpeechRecognition || window.webkitSpeechRecognition;
const promptText = $('promptText'), promptView = $('promptView');
const prompt = { playing: false, offset: 0, last: 0, words: [], els: [], at: 0 };
let recog = null;

const cleanWord = (w) => w.toLowerCase().replace(/[^\p{L}\p{N}]/gu, '');

function setScript(text) {
  localStorage.setItem(SCRIPT_KEY, text);
  promptText.innerHTML = '';
  prompt.words = []; prompt.els = [];
  for (const piece of text.trim().split(/(\s+)/)) {
    if (!piece) continue;
    if (/^\s+$/.test(piece)) { promptText.appendChild(document.createTextNode(piece)); continue; }
    const span = document.createElement('span');
    span.textContent = piece;
    promptText.appendChild(span);
    const word = cleanWord(piece);
    if (word) { prompt.words.push(word); prompt.els.push(span); }
  }
  promptRestart();
}

// Where the reader has got to, given the latest words heard. Looks a little
// ahead of the current place for the last few spoken words in a row. One
// matching word is only trusted when it is the very next word, since short
// common words turn up everywhere.
function matchSpoken(words, at, heard) {
  const said = heard.split(/\s+/).map(cleanWord).filter(Boolean).slice(-6);
  if (!said.length) return at;
  let best = -1, bestRun = 0;
  const end = Math.min(words.length, at + 40);
  for (let i = at; i < end; i++) {
    let run = 0;
    while (run < said.length && i - run >= 0 && words[i - run] === said[said.length - 1 - run]) run++;
    if (run > bestRun) { best = i; bestRun = run; }
  }
  if (bestRun >= 2 || (bestRun === 1 && best === at)) return best + 1;
  return at;
}

function setWordAt(i) {
  for (let k = Math.min(i, prompt.at); k < Math.max(i, prompt.at); k++) prompt.els[k].classList.toggle('said', k < i);
  prompt.at = i;
}

const readingLine = () => promptView.clientHeight * 0.33;
const maxOffset = () => Math.max(0, promptText.scrollHeight - readingLine() - parseFloat(getComputedStyle(promptText).lineHeight));
function placePrompt() { promptText.style.transform = `translateY(${readingLine() - prompt.offset}px)`; }

function promptFrame(now) {
  if (!prompt.playing || !state.prompter) return;
  const dt = Math.min((now - prompt.last) / 1000, 0.1);
  prompt.last = now;
  if (state.follow && recog) {
    // glide to the word being spoken
    const el = prompt.els[Math.min(prompt.at, prompt.els.length - 1)];
    if (el) prompt.offset += (el.offsetTop - prompt.offset) * Math.min(1, dt * 5);
  } else {
    prompt.offset += state.pspeed * dt;
    if (prompt.offset >= maxOffset()) { prompt.offset = maxOffset(); placePrompt(); promptPlay(false); return; }
  }
  placePrompt();
  requestAnimationFrame(promptFrame);
}

function stopListening() {
  if (!recog) return;
  const r = recog;
  recog = null;
  try { r.stop(); } catch (_) { /* already stopped */ }
  if (!state.audio && !recorder) closeAudio();
}

async function startListening() {
  if (!Recognition) { toast('This browser cannot follow your voice. Use Chrome.'); state.follow = false; render(); return; }
  stopListening();
  if (!audioStream) await openAudio();
  const r = new Recognition();
  r.continuous = true;
  r.interimResults = true;
  r.lang = navigator.language || 'en-US';
  const begin = () => {
    // Listen to the camera's microphone where the browser allows a source to
    // be chosen; otherwise it uses the Mac's default microphone.
    const track = audioStream && audioStream.getAudioTracks()[0];
    try { if (track) r.start(track); else r.start(); } catch (_) { try { r.start(); } catch (__) { /* already running */ } }
  };
  r.onresult = (e) => {
    const latest = e.results[e.results.length - 1][0].transcript;
    setWordAt(matchSpoken(prompt.words, prompt.at, latest));
  };
  r.onerror = (e) => {
    if (e.error !== 'not-allowed' && e.error !== 'service-not-allowed') return;
    toast('Speech recognition was not allowed, so the prompter is back to a fixed speed.');
    state.follow = false; recog = null; render();
  };
  // Recognition ends itself after a pause; keep it going while the prompter runs.
  r.onend = () => { if (recog === r) setTimeout(() => { if (recog === r) begin(); }, 250); };
  recog = r;
  begin();
}

function promptPlay(on) {
  if (on && !prompt.words.length) { editScript(); return; }
  prompt.playing = on;
  if (on) {
    if (prompt.offset >= maxOffset() - 1) promptRestart();
    prompt.last = performance.now();
    requestAnimationFrame(promptFrame);
    if (state.follow) startListening();
  } else {
    stopListening();
  }
  renderPrompter();
}

function promptRestart() {
  prompt.offset = 0;
  setWordAt(0);
  placePrompt();
}

function renderPrompter() {
  document.body.classList.toggle('prompting', state.prompter);
  $('btnPrompter').setAttribute('aria-pressed', state.prompter);
  $('pFollow').setAttribute('aria-pressed', state.follow);
  $('pPlay').textContent = prompt.playing ? 'Pause' : 'Start';
  $('pSpeed').value = state.pspeed;
  $('pSpeed').disabled = state.follow;
  promptText.style.fontSize = state.psize + 'px';
  if (state.prompter) placePrompt();
}

function togglePrompter() {
  state.prompter = !state.prompter;
  if (!state.prompter) promptPlay(false);
  render();
  if (state.prompter && !prompt.words.length) editScript();
}

function editScript() {
  $('scriptText').value = localStorage.getItem(SCRIPT_KEY) || '';
  $('scriptDlg').showModal();
}

$('pPlay').addEventListener('click', () => promptPlay(!prompt.playing));
$('pRestart').addEventListener('click', promptRestart);
// Scroll speed, in pixels a second, set by the slider.
$('pSpeed').addEventListener('input', () => { state.pspeed = Number($('pSpeed').value); save(); });
$('pSmaller').addEventListener('click', () => { state.psize = Math.max(18, state.psize - 4); render(); });
$('pBigger').addEventListener('click', () => { state.psize = Math.min(90, state.psize + 4); render(); });
$('pFollow').addEventListener('click', () => {
  state.follow = !state.follow;
  render();
  if (prompt.playing) { if (state.follow) startListening(); else stopListening(); }
});
$('pEdit').addEventListener('click', editScript);
$('scriptCancel').addEventListener('click', () => $('scriptDlg').close());
$('scriptSave').addEventListener('click', () => { setScript($('scriptText').value); $('scriptDlg').close(); });
// Scroll over the prompter to move the script by hand.
$('prompter').addEventListener('wheel', (e) => {
  e.preventDefault();
  prompt.offset = Math.max(0, Math.min(maxOffset(), prompt.offset + e.deltaY));
  if (state.follow) {
    // keep voice following in step with where the script now sits
    let i = prompt.els.findIndex((el) => el.offsetTop >= prompt.offset);
    setWordAt(i < 0 ? prompt.els.length : i);
  }
  placePrompt();
}, { passive: false });
window.addEventListener('resize', () => { if (state.prompter) placePrompt(); });
// A clicked button keeps keyboard focus, and Space would then press it again.
document.addEventListener('click', (e) => { const b = e.target.closest('button'); if (b && !b.closest('dialog')) b.blur(); });
setScript(localStorage.getItem(SCRIPT_KEY) || '');

// ---- Virtual camera (Mac app only) -------------------------------------
// The app can offer this picture to other apps as a camera. The page's part
// is to hand over finished frames: the feed with its LUT and mirror, without
// guides or overlays. The app says whether the camera is on.
let vcam = { available: false, on: false, status: 'off', detail: '' };
let vcamBusy = false;
const vcamCanvas = document.createElement('canvas');
const VCAM_NOTES = { starting: 'Starting…', failed: 'Could not start the virtual camera.' };

function renderVcam() {
  document.body.classList.toggle('has-vcam', Boolean(vcam.available));
  $('btnVcam').setAttribute('aria-pressed', Boolean(vcam.on));
  $('vcamNote').textContent = vcam.detail || VCAM_NOTES[vcam.status]
    || (vcam.status === 'on' ? 'Choose “Pocket Monitor” as the camera in the other app.' : '');
}

async function pollVcam() {
  const next = await fetch('/vcam').then((r) => r.json()).catch(() => null);
  if (next) { vcam = next; renderVcam(); }
}

async function sendVcamFrame() {
  if (vcamBusy || vcam.status !== 'on' || !stream || video.readyState < 2 || !video.videoWidth) return;
  vcamBusy = true;
  try {
    // 1080p is what the camera carries; a 4K feed is scaled down here.
    const scale = Math.min(1, 1080 / video.videoHeight);
    const w = Math.round(video.videoWidth * scale), h = Math.round(video.videoHeight * scale);
    if (vcamCanvas.width !== w || vcamCanvas.height !== h) { vcamCanvas.width = w; vcamCanvas.height = h; }
    const ctx = vcamCanvas.getContext('2d');
    let source = video;
    if (lutActive()) { drawFrame(); source = glc; }
    ctx.setTransform(state.mirror ? -1 : 1, 0, 0, 1, state.mirror ? w : 0, 0);
    ctx.drawImage(source, 0, 0, w, h);
    const blob = await new Promise((resolve) => vcamCanvas.toBlob(resolve, 'image/jpeg', 0.9));
    if (blob) await fetch('/vcam/frame', { method: 'POST', headers: { 'Content-Type': 'application/octet-stream' }, body: blob });
  } catch (_) { /* the next frame will try again */ }
  vcamBusy = false;
}

if (window.pocketNative) {
  $('btnVcam').addEventListener('click', async () => {
    const next = await postJson('/vcam', { on: !vcam.on });
    if (next) { vcam = next; renderVcam(); }
  });
  pollVcam();
  setInterval(pollVcam, 1500);
  // The app calls this 30 times a second. A timer in the page would be slowed
  // down by WebKit whenever the window is hidden or closed.
  window.__vcamTick = sendVcamFrame;
}

// ---- Gimbal and zoom ---------------------------------------------------
// The dev server passes these to the camera over USB (native/gimbal.c). The
// controls only appear while the camera answers.
const FOV = { x: 95, y: 53 }; // degrees seen at 1.0x zoom
let gimbal = null;   // last state the camera reported
let target = null;   // where we are steering it
let pending = {};    // fields changed since the last send
let sending = false, ticking = false, lastTick = 0, slow = false, drag = null;
const held = new Set();

async function gimbalRequest(body) {
  try {
    const res = await fetch('/gimbal', body ? {
      method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body),
    } : undefined);
    const s = await res.json();
    return s.ok ? s : null;
  } catch (_) { return null; }
}

function showZoom(z) { $('zoomVal').textContent = (z / 100).toFixed(1) + '×'; }
function setGimbal(s) {
  gimbal = s;
  document.body.classList.toggle('has-gimbal', Boolean(s));
  if (!s) { target = null; pending = {}; held.clear(); drag = null; }
}
const steering = () => held.size > 0 || drag || sending || Object.keys(pending).length > 0;

// Follow the camera while idle, so moves made with its own joystick are picked up.
async function pollGimbal() {
  if (steering() || document.hidden || !(await hasHelper)) return;
  const s = await gimbalRequest();
  if (steering()) return;
  setGimbal(s);
  if (s) { target = { pan: s.pan, tilt: s.tilt, zoom: s.zoom, roll: s.roll }; showZoom(s.zoom); }
}

function steer(change) {
  if (!target) return;
  for (const [k, v] of Object.entries(change)) {
    const [lo, hi] = gimbal.range[k];
    target[k] = Math.min(hi, Math.max(lo, v));
    pending[k] = true;
  }
  if (pending.zoom) showZoom(target.zoom);
  flushGimbal();
}

// One request at a time: while it is in flight, newer positions replace older ones.
async function flushGimbal() {
  if (sending || !target || !Object.keys(pending).length) return;
  const body = {};
  if (pending.pan || pending.tilt) { body.pan = target.pan; body.tilt = target.tilt; }
  if (pending.zoom) body.zoom = Math.round(target.zoom);
  if (pending.roll) body.roll = Math.round(target.roll);
  pending = {};
  sending = true;
  const s = await gimbalRequest(body);
  sending = false;
  if (!s) { setGimbal(null); return; }
  gimbal = s;
  flushGimbal();
}

function tick(now) {
  const dt = Math.min((now - lastTick) / 1000, 0.1);
  lastTick = now;
  if (!target || !held.size) { ticking = false; return; }
  const k = slow ? 0.25 : 1;
  const turn = 40 * (100 / target.zoom) * k * dt; // slower when zoomed in
  // Mirrored, the picture is flipped left to right, so left and right swap to match what you see.
  const side = state.mirror ? -1 : 1;
  const dPan = (held.has('right') - held.has('left')) * turn * side;
  const dTilt = (held.has('up') - held.has('down')) * turn;
  const dZoom = (held.has('zin') - held.has('zout')) * 120 * k * dt;
  const dRoll = (held.has('rollR') - held.has('rollL')) * 15 * k * dt * side;
  const change = {};
  if (dPan || dTilt) { change.pan = target.pan + dPan; change.tilt = target.tilt + dTilt; }
  if (dZoom) change.zoom = target.zoom + dZoom;
  if (dRoll) change.roll = target.roll + dRoll;
  steer(change);
  requestAnimationFrame(tick);
}
function hold(name) {
  if (!target) return;
  held.add(name);
  if (!ticking) { ticking = true; lastTick = performance.now(); requestAnimationFrame(tick); }
}
function recentre() {
  if (!target) return;
  // Go to whichever way it is already facing: forward (0) or towards you (180).
  steer({ pan: target.pan > 90 ? 180 : 0, tilt: 0, roll: 0 });
}

const GIMBAL_KEYS = {
  ArrowLeft: 'left', ArrowRight: 'right', ArrowUp: 'up', ArrowDown: 'down',
  Equal: 'zin', NumpadAdd: 'zin', Minus: 'zout', NumpadSubtract: 'zout',
  Comma: 'rollL', Period: 'rollR',
};
document.addEventListener('keydown', (e) => {
  if (e.metaKey || e.ctrlKey || e.altKey || /^(SELECT|TEXTAREA|INPUT)$/.test(e.target.tagName) || !target) return;
  slow = e.shiftKey;
  if (e.code === 'Digit0' || e.code === 'Numpad0') { recentre(); return; }
  const name = GIMBAL_KEYS[e.code];
  if (name) { e.preventDefault(); hold(name); }
});
document.addEventListener('keyup', (e) => {
  slow = e.shiftKey;
  held.delete(GIMBAL_KEYS[e.code]);
});
window.addEventListener('blur', () => held.clear());

for (const [id, name] of [['btnZoomIn', 'zin'], ['btnZoomOut', 'zout'],
  ['padUp', 'up'], ['padDown', 'down'], ['padLeft', 'left'], ['padRight', 'right']]) {
  const b = $(id);
  b.addEventListener('pointerdown', (e) => { b.setPointerCapture(e.pointerId); slow = e.shiftKey; hold(name); });
  for (const ev of ['pointerup', 'pointercancel', 'lostpointercapture']) b.addEventListener(ev, () => held.delete(name));
}
$('btnRecentre').addEventListener('click', recentre);
$('padCentre').addEventListener('click', recentre);

// Drag the picture to move the camera, as if pulling the scene.
const stage = $('stage');
stage.addEventListener('pointerdown', (e) => {
  if (!target || e.button !== 0) return;
  drag = { x: e.clientX, y: e.clientY, pan: target.pan, tilt: target.tilt, moved: false, id: e.pointerId };
});
stage.addEventListener('pointermove', (e) => {
  if (!drag || !target) return;
  const dx = e.clientX - drag.x, dy = e.clientY - drag.y;
  if (!drag.moved) {
    if (Math.hypot(dx, dy) < 8) return;
    drag.moved = true;
    stage.setPointerCapture(drag.id);
    document.body.classList.add('dragging');
  }
  const r = overlay.getBoundingClientRect();
  const k = 100 / target.zoom, side = state.mirror ? -1 : 1;
  const fx = vertical ? FOV.y : FOV.x, fy = vertical ? FOV.x : FOV.y;
  steer({ pan: drag.pan - side * (dx / r.width) * fx * k, tilt: drag.tilt + (dy / r.height) * fy * k });
});
for (const ev of ['pointerup', 'pointercancel']) stage.addEventListener(ev, () => {
  drag = null;
  document.body.classList.remove('dragging');
});

setInterval(pollGimbal, 1000);
pollGimbal();

// Let the arrow keys go back to the gimbal after a menu has been used.
document.addEventListener('change', (e) => { if (e.target.tagName === 'SELECT') e.target.blur(); });

// Hide the controls when the pointer rests.
let idleTimer;
function wake() {
  document.body.classList.remove('idle');
  clearTimeout(idleTimer);
  idleTimer = setTimeout(() => {
    if (!$('message').classList.contains('show') && !$('bar').matches(':hover') && !$('pad').matches(':hover')) {
      document.body.classList.add('idle');
    }
  }, 2500);
}
['mousemove', 'mousedown', 'keydown', 'touchstart'].forEach((ev) => document.addEventListener(ev, wake));

if (window.pocketNative) document.body.classList.add('native');
render();
wake();
start();
Promise.all(Object.keys(SLOTS).map((slot) => store('readonly', (s) => s.get(SLOTS[slot].key)).then((saved) => {
  if (saved && applyLut(slot, saved.name, saved.text)) luts[slot].path = saved.path || '';
}).catch(() => {}))).finally(() => { render(); fillLutSelects(); loadLibrary(); });
store('readonly', (s) => s.get('overlayImg')).then((blob) => { if (blob) setOverlayImage(blob, false); }).catch(() => {});

// Installed or hosted, keep a copy of the app so it opens without a connection.
if (import.meta.env.PROD && !window.pocketNative && 'serviceWorker' in navigator) {
  window.addEventListener('load', () => navigator.serviceWorker.register('/sw.js').catch(() => {}));
}
