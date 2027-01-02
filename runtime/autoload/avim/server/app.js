// aVim: the page of ":startserver".  See src/avimserver.c for what is sent.
(() => {
'use strict';
const $ = (s, at = document) => at.querySelector(s);
const el = (tag, cls, text) => {
  const e = document.createElement(tag);
  if (cls) e.className = cls;
  if (text !== undefined) e.textContent = text;
  return e;
};
const svg = (d) => {
  const e = document.createElementNS('http://www.w3.org/2000/svg', 'svg');
  e.setAttribute('viewBox', '0 0 24 24');
  const p = document.createElementNS(e.namespaceURI, 'path');
  p.setAttribute('d', d);
  e.append(p);
  return e;
};
const store = {
  get(k) { try { return localStorage.getItem(k); } catch (e) { return null; } },
  set(k, v) { try { localStorage.setItem(k, v); } catch (e) { /* private mode */ } },
};
const enc = new TextEncoder(), dec = new TextDecoder();

// Encryption: ChaCha20-Poly1305, RFC 8439 ------------------------------------
//
// The browser only has its own for https, and there is no certificate here.

const W = new Uint32Array(16);
function rounds(x) {
  let a = x[0], b = x[1], c = x[2], d = x[3], e = x[4], f = x[5], g = x[6], h = x[7],
    i = x[8], j = x[9], k = x[10], l = x[11], m = x[12], n = x[13], o = x[14], p = x[15];
  for (let r = 0; r < 10; ++r) {
    a = a + e | 0; m ^= a; m = m << 16 | m >>> 16; i = i + m | 0; e ^= i; e = e << 12 | e >>> 20;
    a = a + e | 0; m ^= a; m = m << 8 | m >>> 24; i = i + m | 0; e ^= i; e = e << 7 | e >>> 25;
    b = b + f | 0; n ^= b; n = n << 16 | n >>> 16; j = j + n | 0; f ^= j; f = f << 12 | f >>> 20;
    b = b + f | 0; n ^= b; n = n << 8 | n >>> 24; j = j + n | 0; f ^= j; f = f << 7 | f >>> 25;
    c = c + g | 0; o ^= c; o = o << 16 | o >>> 16; k = k + o | 0; g ^= k; g = g << 12 | g >>> 20;
    c = c + g | 0; o ^= c; o = o << 8 | o >>> 24; k = k + o | 0; g ^= k; g = g << 7 | g >>> 25;
    d = d + h | 0; p ^= d; p = p << 16 | p >>> 16; l = l + p | 0; h ^= l; h = h << 12 | h >>> 20;
    d = d + h | 0; p ^= d; p = p << 8 | p >>> 24; l = l + p | 0; h ^= l; h = h << 7 | h >>> 25;
    a = a + f | 0; p ^= a; p = p << 16 | p >>> 16; k = k + p | 0; f ^= k; f = f << 12 | f >>> 20;
    a = a + f | 0; p ^= a; p = p << 8 | p >>> 24; k = k + p | 0; f ^= k; f = f << 7 | f >>> 25;
    b = b + g | 0; m ^= b; m = m << 16 | m >>> 16; l = l + m | 0; g ^= l; g = g << 12 | g >>> 20;
    b = b + g | 0; m ^= b; m = m << 8 | m >>> 24; l = l + m | 0; g ^= l; g = g << 7 | g >>> 25;
    c = c + h | 0; n ^= c; n = n << 16 | n >>> 16; i = i + n | 0; h ^= i; h = h << 12 | h >>> 20;
    c = c + h | 0; n ^= c; n = n << 8 | n >>> 24; i = i + n | 0; h ^= i; h = h << 7 | h >>> 25;
    d = d + e | 0; o ^= d; o = o << 16 | o >>> 16; j = j + o | 0; e ^= j; e = e << 12 | e >>> 20;
    d = d + e | 0; o ^= d; o = o << 8 | o >>> 24; j = j + o | 0; e ^= j; e = e << 7 | e >>> 25;
  }
  W[0] = a; W[1] = b; W[2] = c; W[3] = d; W[4] = e; W[5] = f; W[6] = g; W[7] = h;
  W[8] = i; W[9] = j; W[10] = k; W[11] = l; W[12] = m; W[13] = n; W[14] = o; W[15] = p;
}
const rd32 = (b, i) => b[i] | b[i + 1] << 8 | b[i + 2] << 16 | b[i + 3] << 24;
function wr32(b, i, v) { b[i] = v; b[i + 1] = v >>> 8; b[i + 2] = v >>> 16; b[i + 3] = v >>> 24; }
function begin(key) {
  const x = new Int32Array(16);
  x[0] = 0x61707865; x[1] = 0x3320646e; x[2] = 0x79622d32; x[3] = 0x6b206574;
  for (let i = 0; i < 8; ++i) x[4 + i] = rd32(key, i * 4);
  return x;
}
function hchacha(key, input) {
  const x = begin(key), out = new Uint8Array(32);
  for (let i = 0; i < 4; ++i) x[12 + i] = rd32(input, i * 4);
  rounds(x);
  for (let i = 0; i < 4; ++i) { wr32(out, i * 4, W[i]); wr32(out, 16 + i * 4, W[12 + i]); }
  return out;
}
function xor(x, counter, data, out, at, n) {
  for (let pos = 0; pos < n; pos += 64) {
    x[12] = counter++;
    rounds(x);
    const end = Math.min(64, n - pos);
    for (let i = 0; i < end; i += 4) {
      const w = W[i >> 2] + x[i >> 2];
      out[at + pos + i] = data[pos + i] ^ w;
      if (i + 1 < end) out[at + pos + i + 1] = data[pos + i + 1] ^ w >>> 8;
      if (i + 2 < end) out[at + pos + i + 2] = data[pos + i + 2] ^ w >>> 16;
      if (i + 3 < end) out[at + pos + i + 3] = data[pos + i + 3] ^ w >>> 24;
    }
  }
}
// 10 limbs of 13 bits: the products stay exact.
function poly1305(key, parts) {
  const r = new Float64Array(10), h = new Float64Array(10), d = new Float64Array(10);
  const t = [];
  for (let i = 0; i < 16; i += 2) t.push(key[i] | key[i + 1] << 8);
  r[0] = t[0] & 0x1fff;
  r[1] = (t[0] >>> 13 | t[1] << 3) & 0x1fff;
  r[2] = (t[1] >>> 10 | t[2] << 6) & 0x1f03;
  r[3] = (t[2] >>> 7 | t[3] << 9) & 0x1fff;
  r[4] = (t[3] >>> 4 | t[4] << 12) & 0x00ff;
  r[5] = t[4] >>> 1 & 0x1ffe;
  r[6] = (t[4] >>> 14 | t[5] << 2) & 0x1fff;
  r[7] = (t[5] >>> 11 | t[6] << 5) & 0x1f81;
  r[8] = (t[6] >>> 8 | t[7] << 8) & 0x1fff;
  r[9] = t[7] >>> 5 & 0x007f;
  for (const m of parts) {
    for (let p = 0; p < m.length; p += 16) {
      // Each part is filled up with zeros.
      const g = (i) => p + i < m.length ? m[p + i] : 0;
      const a = g(0) | g(1) << 8, b = g(2) | g(3) << 8, c = g(4) | g(5) << 8, e = g(6) | g(7) << 8,
        f = g(8) | g(9) << 8, k = g(10) | g(11) << 8, l = g(12) | g(13) << 8, o = g(14) | g(15) << 8;
      h[0] += a & 0x1fff;
      h[1] += (a >>> 13 | b << 3) & 0x1fff;
      h[2] += (b >>> 10 | c << 6) & 0x1fff;
      h[3] += (c >>> 7 | e << 9) & 0x1fff;
      h[4] += (e >>> 4 | f << 12) & 0x1fff;
      h[5] += f >>> 1 & 0x1fff;
      h[6] += (f >>> 14 | k << 2) & 0x1fff;
      h[7] += (k >>> 11 | l << 5) & 0x1fff;
      h[8] += (l >>> 8 | o << 8) & 0x1fff;
      h[9] += o >>> 5 | 0x800;
      for (let i = 0; i < 10; ++i) {
        let s = 0;
        for (let j = 0; j < 10; ++j) s += h[j] * (j <= i ? r[i - j] : 5 * r[i + 10 - j]);
        d[i] = s;
      }
      let carry = 0;
      for (let i = 0; i < 10; ++i) {
        const s = d[i] + carry;
        carry = Math.floor(s / 8192);
        h[i] = s - carry * 8192;
      }
      const s = h[0] + carry * 5;
      carry = Math.floor(s / 8192);
      h[0] = s - carry * 8192;
      h[1] += carry;
    }
  }
  let v = 0n;
  for (let i = 9; i >= 0; --i) v = v * 8192n + BigInt(h[i]);
  v %= (1n << 130n) - 5n;
  for (let i = 15, s = 0n; i >= 0; --i) { s = s << 8n | BigInt(key[16 + i]); if (i === 0) v += s; }
  const out = new Uint8Array(16);
  for (let i = 0; i < 16; ++i) { out[i] = Number(v & 255n); v >>= 8n; }
  return out;
}
class Cipher {
  constructor(key) { this.x = begin(key); this.n = 0; }
  tag(text) {
    const x = this.x, one = new Uint8Array(64), len = new Uint8Array(16);
    xor(x, 0, one, one, 0, 64);
    wr32(len, 8, text.length);
    return poly1305(one, [text, len]);
  }
  turn() {
    this.x[13] = 0; this.x[14] = this.n >>> 0; this.x[15] = Math.floor(this.n / 4294967296);
    ++this.n;
  }
  seal(data) {
    const out = new Uint8Array(data.length + 16);
    this.turn();
    xor(this.x, 1, data, out, 0, data.length);
    out.set(this.tag(out.subarray(0, data.length)), data.length);
    return out;
  }
  open(data) {
    const n = data.length - 16;
    if (n < 0) return null;
    this.turn();
    const text = data.subarray(0, n), tag = this.tag(text);
    let diff = 0;
    for (let i = 0; i < 16; ++i) diff |= tag[i] ^ data[n + i];
    if (diff) return null;
    const out = new Uint8Array(n);
    xor(this.x, 1, text, out, 0, n);
    return out;
  }
}
function linkKey() {
  const s = location.hash.slice(1).replace(/-/g, '+').replace(/_/g, '/');
  try {
    const raw = atob(s);
    if (raw.length !== 16) return null;
    const k = new Uint8Array(32);
    for (let i = 0; i < 16; ++i) k[i] = k[16 + i] = raw.charCodeAt(i);
    return k;
  } catch (e) { return null; }
}
// The menus of the agents -------------------------------------------------------
//
// An agent draws a menu as text and wants arrows and Enter.  This reads such a
// screen, so that the page can show it as something to tap.  "rows" are the last
// lines of the screen as they were sent.  Returns null when there is no menu.

const bare = (s) => s.replace(/\x01.{14}/g, '').replace(/[\x02-\x04]/g, '');
const HINT = /\besc\b[\w ]{0,12}\b(cancel|close|exit|back|dismiss)|\benter\b[\w ]{0,8}\b(select|confirm|save|apply|submit|continue)/i;
const RULE = /^[\s╭╮╰╯┌┐└┘├┤─━═▔▁▄▀╻╹]*$/;
const MARK = /^(\s*)[❯›▶]\s+(?=\S)/;
function readMenu(rows) {
  const raw = rows.map((r) => bare(r || ''));
  // Without the sides of a box, everything stays in its column.
  const txt = raw.map((r) => r.replace(/^(\s*)[│┃|]/, '$1 ').replace(/\s*[│┃|]?\s*$/, ''));
  const empty = (i) => RULE.test(txt[i]);
  let end = txt.length - 1, top = 0, foot = -1;
  // What the keys do is told below a menu.
  for (let block = 0; block < 2 && foot < 0; ++block) {
    while (end >= 0 && empty(end)) --end;
    let from = end;
    while (from > 0 && end - from < 5 && !empty(from - 1)) --from;
    for (let i = end; i >= from && foot < 0; --i) {
      if (HINT.test(txt.slice(i, end + 1).join(' ').replace(/\s+/g, ' '))) foot = i;
    }
    if (foot < 0) end = from - 1;
  }
  if (foot < 0) return null;
  // All of that text, it may be broken into lines.
  while (foot > 0 && !empty(foot - 1) && !MARK.test(txt[foot - 1]) && !/^\s*\d+[.)]\s/.test(txt[foot - 1])
    && /·|\bto\b/.test(txt[foot - 1]) && end - foot < 5) --foot;
  const hint = txt.slice(foot, end + 1).join(' ').replace(/\s+/g, ' ').trim();
  // Where it starts: the top of its box, or the line above it.
  const side = /^(\s*)[│┃]/.exec(raw[foot]);
  for (let i = foot - 1; i >= 0; --i) {
    if (side ? /[╭┌]/.test(raw[i][side[1].length] || '') : /^\s*[─━═▔]{10,}\s*$/.test(raw[i])) { top = i + 1; break; }
  }

  const menu = {title: '', text: [], items: [], on: -1, across: false, step: null, hint, above: false, below: false,
    once: /\bs to use (for )?this session only/i.test(hint)};
  const used = new Set();
  const item = (i, label, desc) => {
    used.add(i);
    const parts = label.trim().split(/\s{2,}/);
    const box = /^(\[[ xX✓✔]\]|[☐☑☒◯◉])\s*/.exec(parts[0]);
    const it = {line: i, label: parts[0].replace(/\s*[✔✓]$/, ''), desc: [parts.slice(1).join(' '), desc || ''].filter(Boolean).join(' '),
      now: /[✔✓]\s*$/.test(parts[0]), check: null, fold: /^(more|show (more|all|less|fewer)|fewer)\b/i.test(parts[0])};
    if (box) { it.check = !/\[ \]|[☐◯]/.test(box[1]); it.label = it.label.slice(box[0].length); it.now = false; }
    menu.items.push(it);
    return it;
  };
  // An arrow in front: there are more than the agent shows at once.
  const NUM = /^(\s*)(?:[❯›▶>]\s*)?(?:([↑↓])\s*)?(\d+)[.)]\s+(?=\S)/;

  // A scale: a mark on a line, with the words below it.
  const scale = txt.findIndex((r, i) => i >= top && i < foot && /▲/.test(r) && /^[\s─━▲┼┬┴╌]+$/.test(r));
  let first = -1;
  for (let i = foot - 1, n = 1e9; i >= top; --i) {
    const m = NUM.exec(txt[i]);
    if (!m) continue;
    if (+m[3] >= n) break;
    n = +m[3];
    if (n === 1 || m[2] === '↑') { first = i; break; }
  }
  const search = txt.findIndex((r, i) => i >= top && i < foot && /^\s*([❯›>⌕]\s*)?\S?\s*(Search|Filter|Type to (search|filter))\b/i.test(r));
  if (scale > 0) {
    menu.across = true;
    used.add(scale);
    const at = txt[scale].indexOf('▲');
    let best = 1e9;
    for (const m of (txt[scale + 1] || '').matchAll(/\S+/g)) {
      const it = item(scale + 1, m[0]), far = Math.abs(m.index + m[0].length / 2 - at);
      if (far < best) { best = far; menu.on = menu.items.length - 1; }
      it.now = false;
    }
    if (menu.items.length < 2) return null;
    menu.items[menu.on].now = true;
    // The words at its ends say nothing here.
    if (/^\s*\S+\s{3,}\S+$/.test(txt[scale - 1])) used.add(scale - 1);
  } else if (first >= 0) {
    let last = null, want = +NUM.exec(txt[first])[3];
    for (let i = first; i < foot; ++i) {
      const m = NUM.exec(txt[i]), more = /^\s*(?:[❯›▶]\s*)?[▸▹►‣▾▿▼]\s+(\S.*)$/.exec(txt[i]);
      if (m && +m[3] === want) {
        ++want;
        if (m[2] === '↑') menu.above = true;
        if (m[2] === '↓') menu.below = true;
        last = item(i, txt[i].slice(m[0].length));
      } else if (more || (MARK.test(txt[i]) && i !== search)) {
        last = item(i, more ? more[1] : txt[i].replace(MARK, ''));
        if (more) last.fold = true;
      } else if (last && !empty(i) && !empty(i - 1) && !/←\/→/.test(txt[i])) {
        // The rest of a long one.
        const s = txt[i].trim();
        if (last.desc) last.desc += ' ' + s; else last.label += ' ' + s;
        used.add(i);
        continue;
      } else { if (!empty(i)) last = null; continue; }
      if (MARK.test(txt[i]) || /^\s*>/.test(txt[i])) menu.on = menu.items.length - 1;
    }
  } else {
    let at = -1, col;
    for (let i = foot - 1; i >= top && at < 0; --i) if (i !== search && MARK.test(txt[i])) at = i;
    // Or it only has another background.
    const ground = (r) => { const m = /\x01.{6}(.{6})/.exec(r || ''); return m ? m[1] : '16181d'; };
    if (at < 0 && search >= 0) {
      const near = [];
      for (let i = top; i < foot; ++i) if (i !== search && !empty(i)) near.push(i);
      const other = near.filter((i) => ground(rows[i]) !== '16181d');
      if (other.length === 1) at = other[0];
    }
    const from = at >= 0 ? at : search >= 0 ? (() => { for (let i = search - 1; i >= top; --i) if (!empty(i)) return i; return -1; })() : -1;
    if (from >= 0) {
      col = (MARK.exec(txt[from]) || /^\s*/.exec(txt[from]))[0].length;
      const dent = (i) => (MARK.exec(txt[i]) || /^\s*/.exec(txt[i]))[0].length;
      let a = from, b = from;
      while (a > top && a - 1 !== search && (empty(a - 1) || dent(a - 1) >= col)) --a;
      while (b + 1 < foot && b + 1 !== search && (empty(b + 1) || dent(b + 1) >= col) && !/←\/→/.test(txt[b + 1])) ++b;
      const groups = [];
      for (let i = a, open = false; i <= b; ++i) {
        if (empty(i)) { open = false; continue; }
        if (!open) groups.push([]);
        open = true;
        groups[groups.length - 1].push(i);
      }
      // With empty lines in between each of them is one, of some lines.
      const big = groups.length > 1 && groups.every((g) => g.length < 4) && groups.filter((g) => g.length > 1).length * 2 >= groups.length;
      for (const g of groups) {
        let it = null;
        g.forEach((i, k) => {
          if (big ? k : it && dent(i) > col) { it.desc += (it.desc ? ' ' : '') + txt[i].trim(); used.add(i); return; }
          it = item(i, txt[i].replace(MARK, ''));
          if (i === at) menu.on = menu.items.length - 1;
        });
      }
    }
  }
  // Something that is changed with the left and right arrows.
  for (let i = top; i < foot; ++i) {
    if (used.has(i)) continue;
    const m = /^\s*(?:[^\w\s]\s+)?(\S.*?)\s+[(]?←\/→\s*(to )?(adjust|change)/i.exec(txt[i])
      || (/←\/→/.test(hint) && !menu.items.length && /^\s*([A-Z][\w -]*:)\s+(.+?)$/.exec(txt[i]));
    if (!m) continue;
    const value = / to |^to |adjust/.test(m[0]) ? m[1] : m[2];
    menu.step = {name: value === m[2] ? m[1].slice(0, -1) : '', value: value.replace(/^[‹«◂<]\s*|\s*[›»▸>]$/g, '').trim(),
      less: !(/[›»▸]\s*$/.test(txt[i]) && !/[‹«◂]/.test(txt[i])), more: !(/[‹«◂]/.test(txt[i]) && !/[›»▸]\s*$/.test(txt[i]))};
    used.add(i);
  }
  let gap = true;
  for (let i = top; i < foot; ++i) {
    if (used.has(i) || i === search) { gap = true; continue; }
    if (empty(i)) { gap = true; continue; }
    const s = txt[i].trim().replace(/^[│┃|]\s*|\s*[│┃|]$/g, '');
    if (!menu.title) menu.title = s;
    else if (gap || !menu.text.length) menu.text.push(s);
    else menu.text[menu.text.length - 1] += '\n' + s;
    gap = false;
  }
  menu.sign = [menu.title, menu.across, ...menu.items.map((i) => i.label)].join('\n');
  return menu;
}
// The mode of an agent, from the text around its prompt.  "at" is the row with the
// cursor.  The agents have other words for it, what it means is the same:
// ask, edits, plan, auto, pilot, free, locked or build.  '' when none is shown.
const MODE_WORDS = [['ask', /^(manual|default|normal|interactive)( mode)?( on)?$/i], ['edits', /^(auto-)?accept(ing)? edits( mode)?( on)?$/i],
  ['plan', /^plan( mode)?( on)?$/i], ['auto', /^auto(-review| mode)( on)?$/i], ['pilot', /^autopilot( mode)?( on)?$/i],
  ['free', /^(bypass permissions|always-approve|yolo)( mode)?( on)?$/i], ['locked', /^don['’]t ask( mode)?( on)?$/i]];
const MODE_MORE = {grok: [['auto', /^auto$/i]], opencode: [['build', /^build\b/i], ['plan', /^plan\b/i]]};
function readMode(rows, at, agent) {
  const txt = rows.map((r) => bare(r || '')), near = txt.slice(at + 1);
  // It may be in the line above the prompt.
  for (let i = at; i >= Math.max(0, at - 12); --i) if (/[─━▔▀]{3}/.test(txt[i])) { near.unshift(txt[i]); break; }
  // "shift+tab to plan" is about the next one.
  const s = near.join('\n').replace(/\(?\b(shift|ctrl)\s*\+\s*\w+(\s+(to\s+)?(accept\s+edits|plan|manual|cycle|toggle|switch\s+mode))?((?! {2})[^·•|│)\n])*\)?/gi, ' · ');
  for (const part of s.split(/[·•|│\n()]|\s{2,}|[─━▔▀╭╮╰╯┌┐└┘]+/)) {
    const t = part.replace(/^[^\p{L}]+|[^\p{L}]+$/gu, '');
    for (const [id, re] of MODE_WORDS.concat(MODE_MORE[agent] || [])) if (re.test(t)) return id;
  }
  return '';
}
if (typeof module !== 'undefined') { module.exports = {hchacha, Cipher, poly1305, readMenu, readMode}; return; }

// The connection ---------------------------------------------------------------

const app = $('#app'), net = $('#net');
let ws = null, tx = null, rx = null, ready = false, ended = false;
let tries = 0, retry = 0, lostAt = 0, heard = 0, everReady = false;

function send(text) {
  if (!ready) return false;
  ws.send(tx.seal(typeof text === 'string' ? enc.encode(text) : text));
  return true;
}
function connect() {
  clearTimeout(retry);
  retry = 0;
  if (ws || ended) return;
  const key = linkKey();
  if (!key) {
    over('This link is not complete', 'Scan the code that aVim shows after :startserver.');
    return;
  }
  const mine = crypto.getRandomValues(new Uint8Array(17));
  mine[0] = 1;
  let sock;
  try { sock = new WebSocket('ws://' + location.host + '/ws'); } catch (e) { later(); return; }
  ws = sock;
  sock.binaryType = 'arraybuffer';
  const slow = setTimeout(() => { if (ws === sock && !ready) drop(sock); }, 5000);
  sock.onopen = () => sock.send(mine);
  sock.onmessage = (ev) => {
    if (ws !== sock) return;
    const data = new Uint8Array(ev.data);
    heard = performance.now();
    if (!rx) {
      const k = hchacha(hchacha(key, mine.subarray(1)), data);
      tx = new Cipher(hchacha(k, enc.encode('aVim client key\0')));
      rx = new Cipher(hchacha(k, enc.encode('aVim server key\0')));
      ready = true;
      send('PING');
      send(openLine());
      sendSize(true);
      return;
    }
    const text = rx.open(data);
    if (!text) { drop(sock); return; }
    if (!everReady || tries || lostAt) {
      everReady = true; tries = 0; lostAt = 0;
      net.hidden = true;
      over();
      clearTimeout(slow);
    }
    take(dec.decode(text));
  };
  sock.onclose = sock.onerror = () => { clearTimeout(slow); drop(sock); };
}
function drop(sock) {
  if (ws !== sock) return;
  ws = tx = rx = null;
  ready = false;
  sock.onclose = sock.onerror = sock.onmessage = null;
  try { sock.close(); } catch (e) { /* closed already */ }
  if (ended) return;
  if (!lostAt) lostAt = performance.now();
  saidLost();
  later();
}
function later() {
  ++tries;
  if (!document.hidden) retry = setTimeout(connect, Math.min(3000, 120 * 1.7 ** tries));
  // A short gap is not worth a word.
  setTimeout(() => {
    if (ready || ended || !lostAt) return;
    net.hidden = false;
    net.textContent = 'Connecting to the computer…';
  }, 700);
  if (tries > 6) {
    over('The computer does not answer',
      everReady ? 'The remote session may be closed, the computer may be asleep, or this device left its network.'
        : 'This device has to be in the same network as the computer, and the remote session has to be open.', true);
  }
}
function wake() {
  if (document.hidden || ended) return;
  if (!ws) { tries = Math.min(tries, 3); connect(); return; }
  if (ready) {
    // A phone that slept may have a connection that is gone.
    const before = heard, sock = ws;
    send('PING');
    sendSize(true);
    setTimeout(() => { if (ws === sock && heard === before) drop(sock); }, 2000);
  }
}
document.addEventListener('visibilitychange', wake);
addEventListener('online', wake);
addEventListener('pageshow', wake);
setInterval(() => {
  if (!ready || document.hidden) return;
  if (performance.now() - heard > 14000) { drop(ws); return; }
  if (performance.now() - heard > 5000) send('PING');
}, 2500);

function over(title, text, again) {
  const o = $('#over');
  o.hidden = !title;
  // Nothing in the list works then.
  app.classList.toggle('over', !!title);
  if (!title) return;
  drawer(false);
  $('h2', o).textContent = title;
  $('p', o).textContent = text;
  $('button', o).hidden = !again;
}
$('#over button').onclick = () => { tries = 1; over(); net.hidden = false; connect(); };

function take(s) {
  const nl = s.indexOf('\n'), head = nl < 0 ? s : s.slice(0, nl), rest = nl < 0 ? '' : s.slice(nl + 1);
  switch (s[0]) {
    case 'T': takeTable(head.slice(2), rest); break;
    case 'F': takeFrame(head, rest); break;
    case 'I': takeList(+head.slice(2), rest); break;
    case 'D': case 'L': takeLook(head, rest); break;
    case 'V': takeFile(head, rest); break;
    case 'C': takeColors(head, rest); break;
    case 'S': { const p = head.split(' '); said(+p[1], p[2]); break; }
    case 'N': if (creating) { creating = false; closeDialog(); go(+head.slice(2)); } break;
    case 'E': failed(head.slice(2).replace(/^aVim: /, '')); break;
    case 'X':
      ended = true;
      closeDialog();
      net.hidden = true;
      over('This remote session is closed', 'The sessions are back on the computer, with everything you did here.');
      drop(ws);
      break;
  }
}

// The sessions -------------------------------------------------------------------

const STATE = ['No agent', 'Waiting for you', 'Working', 'Needs a look'];
let table = [], host = '', view = 0, creating = false;
const docs = new Map();       // what is known of each session
const byId = (id) => table.find((r) => r.id === id);
const accent = (r) => r && /^#[0-9a-f]{6}$/i.test(r.accent) ? r.accent : '#b7c83d';

function takeTable(name, rest) {
  const old = new Map(table.map((r) => [r.id, r]));
  host = name;
  table = [];
  for (const line of rest.split('\n')) {
    if (!line) continue;
    const f = line.split('\t');
    table.push({id: +f[0], name: f[1], accent: f[2], tree: f[4], state: +f[5], added: +f[6],
      deleted: +f[7], fresh: +f[8], agent: f[9] || '', idle: 0});
  }
  for (const r of table) {
    const was = old.get(r.id);
    // Since when it has no agent: a session that just started gets one.
    if (!r.state && !r.agent) {
      r.idle = was && was.idle || performance.now();
      if (r.id === view) setTimeout(drawSession, 1600);
    }
    // Something was written in it.
    if (was && r.id === lookId() && (was.added !== r.added || was.deleted !== r.deleted || was.state !== r.state)) lookSoon();
    if (was && was.state !== 3 && r.state === 3 && r.id !== view) {
      toast(r.name + ' needs a look', false, () => go(r.id));
    }
  }
  for (const id of docs.keys()) if (!byId(id)) docs.delete(id);
  for (const id of looks.keys()) if (!byId(id)) looks.delete(id);
  if (view && table.length && !byId(view)) { toast('That session is closed'); go(0, true); }
  drawAll();
}
function drawAll() {
  $('#host').textContent = host;
  $('#count').textContent = table.length;
  drawList();
  drawLook();
  if (!view) drawHome();
  drawSession();
}
function meta(r) {
  const m = el('span', 'meta'), d = el('i', 'dot');
  d.dataset.s = r.state;
  d.style.setProperty('--c', accent(r));
  m.append(d, el('span', '', r.state ? STATE[r.state] : STATE[0]));
  if (r.added) m.append(el('em', '', '+' + r.added));
  if (r.deleted) { const e = el('em', '', '−' + r.deleted); if (!r.added) m.append(el('em')); m.append(e); }
  return m;
}
const sign = (r) => [r.name, r.accent, r.state, r.added, r.deleted, r.agent].join('\t');
// Only what changed is made again: a tap that is going on is not lost.
function keep(parent, sel, rows, make) {
  const have = new Map([...parent.querySelectorAll(sel)].map((e) => [e.dataset.id, e]));
  const all = [];
  for (const r of rows) {
    let e = have.get(String(r.id));
    have.delete(String(r.id));
    if (!e) { e = el(...make.tag); e.dataset.id = r.id; make.init(e, r); }
    if (e.sign !== sign(r)) { e.sign = sign(r); make.fill(e, r); }
    all.push(e);
  }
  for (const e of have.values()) e.remove();
  all.forEach((e, i) => { if (!e.parentNode || parent.children[i + (make.skip || 0)] !== e) parent.insertBefore(e, parent.children[i + (make.skip || 0)] || null); });
  return all;
}
function drawList() {
  const rows = keep($('#list'), '.row', table, {
    tag: ['div', 'row'],
    init(e, r) {
      const b = el('button'); b.type = 'button'; b.onclick = () => { drawer(false); go(r.id); };
      e.append(b);
      if (r.id !== 1) {
        const x = el('button', 'x'); x.type = 'button'; x.append(svg('M6 6l12 12M18 6L6 18'));
        x.onclick = () => askClose(r.id);
        e.append(x);
      }
    },
    fill(e, r) {
      e.style.setProperty('--c', accent(r));
      e.firstChild.replaceChildren(el('b', '', r.name), meta(r));
      if (e.children[1]) e.children[1].setAttribute('aria-label', 'Close ' + r.name);
    },
  });
  for (const e of rows) e.classList.toggle('on', +e.dataset.id === view);
  $('#burger').classList.toggle('look', table.some((r) => r.state === 3 && r.id !== view));
}

// The home page: session 1, and the others around it or below it.
function drawHome() {
  const field = $('#field'), W = field.clientWidth, H = field.clientHeight;
  if (!W || !table.length) return;
  const nodes = keep(field, '.node:not(.ghost)', table, {
    tag: ['button', 'node fresh'], skip: 1,
    init(e, r) { e.type = 'button'; e.onclick = () => go(r.id); },
    fill(e, r) {
      const top = el('span', 'node-top'), m = el('span', 'meter');
      top.append(el('b', '', r.name));
      m.append(el('i'));
      e.dataset.s = r.state;
      e.style.setProperty('--c', accent(r));
      e.replaceChildren(top, meta(r), m);
    },
  });
  let ghost = $('.ghost.node', field);
  if (!ghost) {
    ghost = el('button', 'node ghost');
    ghost.type = 'button';
    ghost.append(el('b', '', '+ session'), el('span', 'meta', 'another task'));
    ghost.firstChild.className = '';
    const top = el('span', 'node-top'); top.append(ghost.firstChild); ghost.prepend(top);
    ghost.onclick = askNew;
    field.append(ghost);
  }
  const all = [...nodes, ghost], n = all.length - 1, at = [];
  const ring = W >= 700 && H >= 420 && n <= 8;
  const w = ring ? Math.min(216, W * .25) : Math.min(230, (W - 48) / 2), h = 84;
  let high = H, cols = 0;
  if (ring) {
    at.push([W / 2, H / 2]);
    const rx = Math.min(W / 2 - w / 2 - 28, 430), ry = Math.min(H / 2 - h / 2 - 30, 300);
    for (let i = 0; i < n; ++i) {
      const a = (n === 1 ? -Math.PI / 5 : -Math.PI / 2 + (i + .5) * 2 * Math.PI / n);
      at.push([W / 2 + rx * Math.cos(a), H / 2 + ry * Math.sin(a)]);
    }
  } else {
    cols = Math.max(2, Math.min(4, Math.floor((W - 16) / (w + 16))));
    const gap = (W - cols * w) / (cols + 1);
    at.push([W / 2, 34 + h / 2]);
    for (let i = 0; i < n; ++i) {
      const c = i % cols, r = Math.floor(i / cols);
      at.push([gap + w / 2 + c * (w + gap), 34 + h + 64 + h / 2 + r * (h + 34) + (c % 2 ? 22 : 0)]);
    }
    high = Math.max(H, at[n][1] + h / 2 + 40);
  }
  const edges = $('#edges');
  edges.setAttribute('width', W);
  edges.setAttribute('height', high);
  const paths = [];
  all.forEach((e, i) => {
    const [x, y] = at[i];
    e.style.width = w + 'px';
    e.style.height = h + 'px';
    e.style.transform = `translate(${Math.round(x - w / 2)}px,${Math.round(y - h / 2)}px)`;
    if (e.classList.contains('fresh')) requestAnimationFrame(() => e.classList.remove('fresh'));
    if (!i) return;
    const p = document.createElementNS(edges.namespaceURI, 'path');
    const [a, b] = at[0];
    p.setAttribute('d', ring ? `M${a} ${b}L${x} ${y}` : cols > 2 ? `M${a} ${b}C${a} ${b + 110} ${x} ${y - 110} ${x} ${y}`
      : `M${a} ${b}V${y - 14}Q${a} ${y} ${a + Math.sign(x - a) * 12} ${y}H${x}`);
    if (e === ghost) p.setAttribute('class', 'ghost');
    paths.push(p);
  });
  edges.replaceChildren(...paths);
}

function go(id, replace) {
  if (id && !byId(id) && table.length && !creating) {
    // It was made just now, its row comes with the next table.
    docs.delete(id);
  }
  const same = id === view;
  if (!same) {
    const d = docs.get(view);
    if (d) { d.top = term.scrollTop; d.text = text.value; }
    view = id;
    history[replace ? 'replaceState' : 'pushState']({id}, '', location.href);
    shown(true);
  }
}
addEventListener('popstate', (ev) => {
  const d = docs.get(view);
  if (d) { d.top = term.scrollTop; d.text = text.value; }
  closeDialog();
  drawer(false);
  view = ev.state && ev.state.id || 0;
  shown(true);
});
const openLine = () => {
  const d = docs.get(view);
  return d && d.epoch ? `OPEN ${view} ${d.epoch} ${d.seq} ${d.from}` : `OPEN ${view} 0 0 0`;
};
function shown(tell) {
  app.dataset.view = view ? 'session' : 'home';
  if (view) store.set('avim-last', view);
  showKeys(false);
  hushed = '';
  $('#ask').hidden = true;
  text.value = (docs.get(view) || {}).text || '';
  grow();
  for (const e of lines.values()) e.remove();
  lines.clear();
  if (tell) { send(openLine()); if (view) sendSize(true); }
  drawAll();
  const d = docs.get(view);
  if (view && d && d.epoch) { layout(d); pinned = d.pinned !== false; paint(); term.scrollTop = pinned ? 1e9 : d.top; paint(); }
  else { pinned = true; doc.style.height = '0'; $('#cursor').hidden = true; }
  $('#latest').hidden = pinned;
  lookAtMenu();
}
const agentOf = (r) => r && r.state ? r.agent || 'agent' : '';
let sessionSign = '';
function drawSession() {
  const r = byId(view);
  document.documentElement.style.setProperty('--accent', view ? accent(r) : '#b7c83d');
  const b = $('#title b'), s = $('#title span');
  b.textContent = view ? r ? r.name : '…' : 'aVim';
  s.textContent = view ? r ? [agentOf(r), STATE[r.state]].filter(Boolean).join(' · ') : '' : host;
  const waiting = table.filter((t) => t.state === 3).length;
  document.title = (waiting ? `(${waiting}) ` : '') + (view && r ? r.name + ' · aVim' : 'aVim');
  if (!view) return;
  const none = !!r && !!r.idle && performance.now() - r.idle > 1500;
  $('#none').hidden = !none;
  term.hidden = $('#dock').hidden = none;
  const now = view + '\t' + (r ? r.agent : '');
  if (now !== sessionSign) { sessionSign = now; drawChips(r); }
  drawSend();
}

// The screen of an agent ----------------------------------------------------------

const term = $('#term'), doc = $('#doc'), text = $('#text'), direct = $('#direct');
const SIZES = [10, 11, 12, 13, 14, 16];
let font = +store.get('avim-font') || (matchMedia('(min-width:821px)').matches ? 13 : 12);
let cw = 7.2, rh = 16, pinned = true, queued = false, lastSize = '';
const lines = new Map();      // the rows that are in the page
const widths = new Map();     // whether a character is as wide as a cell
const canvas = document.createElement('canvas').getContext('2d');

function measure() {
  term.style.fontSize = font + 'px';
  const e = el('span', 'line', 'M'.repeat(100));
  doc.append(e);
  cw = e.getBoundingClientRect().width / 100 || font * .6;
  e.remove();
  rh = Math.round(font * 1.3);
  term.style.lineHeight = rh + 'px';
  canvas.font = font + 'px ' + getComputedStyle(term).fontFamily;
  widths.clear();
  const c = $('#cursor');
  c.style.width = cw + 'px';
  c.style.height = rh + 'px';
}
// The agent gets a screen as wide as this one, and much higher: then a long part
// of its thread is here, and scrolling needs nothing from the computer.
let tallest = 0, wideAt = 0, cols = 0;
function sendSize(force) {
  const box = $('main').clientWidth - 2 * parseFloat(getComputedStyle(term).paddingLeft || 8);
  const width = innerWidth;
  // The keyboard of a phone takes height, the agent does not have to know.
  if (width !== wideAt) { wideAt = width; tallest = 0; }
  tallest = Math.max(tallest, innerHeight);
  cols = Math.max(20, Math.min(160, Math.floor((box - 2) / cw)));
  const rows = Math.max(Math.ceil(tallest / rh), Math.min(400, Math.floor(24000 / cols)));
  const s = `SIZE ${rows} ${cols}`;
  if (!force && s === lastSize) return;
  if (send(s)) lastSize = s;
}

function takeFrame(head, rest) {
  const f = head.split(' ').slice(1).map(Number), id = f[0];
  let d = docs.get(id);
  if (!d || d.epoch !== f[1]) {
    const was = d;
    d = {lines: [], from: f[11], up: 0, text: was ? was.text : '', pinned: true};
    docs.set(id, d);
    if (id === view) { for (const e of lines.values()) e.remove(); lines.clear(); pinned = true; }
  }
  const before = d.epoch ? {screen: d.total - d.rows, total: d.total, flags: d.flags, rows: d.rows, cols: d.cols} : null;
  const anchor = id === view && !pinned && before ? topLine(d) : null;
  const from = f[11];
  const edits = [];
  if (from < d.from) d.lines = new Array(d.from - from).concat(d.lines);
  else if (from > d.from) d.lines.splice(0, from - d.from);
  d.from = from;
  d.lines.length = f[4] - from;
  for (let p = 0; p < rest.length;) {
    let e = rest.indexOf('\n', p);
    if (e < 0) e = rest.length;
    const sp = rest.indexOf(' ', p), i = +rest.slice(p, sp) - from;
    if (i >= 0 && i < d.lines.length) {
      edits.push([i + from, d.lines[i]]);
      d.lines[i] = rest.slice(sp + 1, e);
      if (id === view) { const l = lines.get(i + from); if (l) l.old = true; }
    }
    p = e + 1;
  }
  [, d.epoch, d.seq, d.origin, d.total, d.rows, d.cols, d.flags, d.row, d.col, d.on] = f;
  let shift = 0;
  if (before && d.flags & 1 && before.flags & 1 && before.rows === d.rows && before.cols === d.cols
      && edits.length > 6) {
    shift = shiftOf(d, edits);
    d.up = Math.max(0, d.up + (wheeling ? shift : 0));
  }
  if (id !== view) return;
  layout(d);
  if (anchor) { anchor.line += shift; d.anchor = anchor; }
  wheelCame(shift);
  d.menu = undefined;
  for (const f of [...onFrame]) f();
  lookAtMenu();
  drawMode();
  draw();
}
// A program with its own screen moves the text in it.  By how many rows, so that
// what is being read stays where it is?
function shiftOf(d, edits) {
  const now = new Map(), votes = new Map();
  const screen = d.total - d.rows;
  for (let i = screen; i < d.total; ++i) {
    const s = bare(d.lines[i - d.from] || '').trim();
    if (s.length < 4) continue;
    now.set(s, now.has(s) ? -1 : i);      // more than once says nothing
  }
  let all = 0;
  const seen = new Set();
  for (const [i, was] of edits) {
    const s = bare(was || '').trim();
    if (s.length < 4 || seen.has(s)) continue;
    seen.add(s);
    const to = now.get(s);
    if (to === undefined || to < 0) continue;
    ++all;
    votes.set(to - i, (votes.get(to - i) || 0) + 1);
  }
  let best = 0, count = 0;
  for (const [k, n] of votes) if (n > count) { best = k; count = n; }
  return count >= 3 && count * 2 > all ? best : 0;
}

// Which lines are shown: on a high screen an agent leaves much of it empty.
function layout(d) {
  const screen = d.total - d.rows, map = [];
  let last = d.total - 1;
  const empty = (i) => { const s = d.lines[i - d.from]; return !s || (s.charCodeAt(0) < 33 && !/[^ ]/.test(bare(s))); };
  const cursor = screen + d.row;
  while (last > cursor && empty(last)) --last;
  for (let i = Math.max(screen, d.from), blank = 0; i <= last; ++i) {
    blank = empty(i) && i !== cursor ? blank + 1 : 0;
    if (blank < 3) map.push(i);
  }
  d.map = map;
  d.head = Math.max(0, screen - d.from);       // before the screen: all of them
  d.count = d.head + map.length;
  // Back from a line to its place.
  d.place = new Map(map.map((l, i) => [l, d.head + i]));
}
const lineAt = (d, y) => y < d.head ? d.from + y : d.map[Math.min(y - d.head, d.map.length - 1)];
function placeOf(d, line) {
  if (line - d.from < d.head) return Math.max(0, line - d.from);
  for (let l = Math.min(line, d.total - 1); l >= d.total - d.rows; --l) if (d.place.has(l)) return d.place.get(l);
  return d.head;
}
function topLine(d) {
  const y = Math.max(0, Math.floor(term.scrollTop / rh));
  return d.count ? {line: lineAt(d, y), off: term.scrollTop - y * rh} : null;
}

// Colours and attributes of a line, see ROW_COLOR in src/avimagent.c.
const PLAIN = 'f0f0f016181d00';
function render(e, s) {
  const out = [];
  let style = PLAIN, run = '';
  const styled = (n) => {
    if (style === PLAIN) return;
    const fg = style.slice(0, 6), bg = style.slice(6, 12), at = parseInt(style.slice(12), 16);
    if (fg !== 'f0f0f0') n.style.color = '#' + fg;
    if (bg !== '16181d') n.style.backgroundColor = '#' + bg;
    if (at & 1) n.style.fontWeight = '700';
    if (at & 2) n.style.fontStyle = 'italic';
    if (at & 12) n.style.textDecorationLine = (at & 4 ? 'underline ' : '') + (at & 8 ? 'line-through' : '');
  };
  const flush = () => {
    if (!run) return;
    if (style === PLAIN) out.push(run);
    else { const n = el('span', '', run); styled(n); out.push(n); }
    run = '';
  };
  const cell = (t, n) => {
    flush();
    const c = el('span', 'cell', t);
    c.style.width = n * cw + 'px';
    styled(c);
    out.push(c);
  };
  for (let i = 0; i < s.length; ++i) {
    const c = s.charCodeAt(i);
    if (c === 1) { flush(); style = s.slice(i + 1, i + 15); i += 14; }
    else if (c === 2 || c === 3) {
      let end = s.indexOf('\x04', i);
      if (end < 0) end = s.length;
      cell(s.slice(i + 1, end), c - 1);
      i = end;
    } else if (c < 127) run += s[i];
    else {
      const ch = String.fromCodePoint(s.codePointAt(i));
      let fits = widths.get(ch);
      if (fits === undefined) {
        fits = Math.abs(canvas.measureText(ch).width - cw) < .02 * cw;
        widths.set(ch, fits);
      }
      if (fits) run += ch; else cell(ch, 1);
      i += ch.length - 1;
    }
  }
  flush();
  e.replaceChildren(...out);
}

function draw() {
  if (queued) return;
  queued = true;
  requestAnimationFrame(() => { queued = false; paint(); });
}
function paint() {
  const d = docs.get(view);
  if (!d || !d.epoch) return;
  const height = d.count * rh + 8;
  if (d.height !== height || doc.style.height !== height + 'px') { d.height = height; doc.style.height = height + 'px'; }
  const wide = Math.ceil(d.cols * cw);
  doc.style.minWidth = wide > term.clientWidth ? wide + 'px' : '';
  if (pinned) { const max = height - term.clientHeight; if (Math.abs(term.scrollTop - max) > 1) term.scrollTop = Math.max(0, max); }
  else if (d.anchor) {
    const want = placeOf(d, d.anchor.line) * rh + d.anchor.off;
    if (Math.abs(term.scrollTop - want) > 1) term.scrollTop = want;
  }
  d.anchor = null;
  const room = term.clientHeight, first = Math.max(0, Math.floor((term.scrollTop - room * .6) / rh)),
    last = Math.min(d.count, Math.ceil((term.scrollTop + room * 1.6) / rh));
  const want = new Set(), menu = menuLines(d);
  for (let y = first; y < last; ++y) {
    const i = lineAt(d, y);
    want.add(i);
    let e = lines.get(i);
    if (!e) { e = el('div', 'line'); e.old = true; e.y = -1; lines.set(i, e); doc.append(e); }
    if (e.old) { render(e, d.lines[i - d.from] || ''); e.old = false; }
    if (e.y !== y) { e.y = y; e.style.transform = `translateY(${y * rh}px)`; }
    const key = menu.get(i);
    if (e.key !== key) { e.key = key; e.classList.toggle('tap', !!key); }
  }
  for (const [i, e] of lines) if (!want.has(i)) { e.remove(); lines.delete(i); }
  const c = $('#cursor');
  c.hidden = !d.on;
  if (d.on) c.style.transform = `translate(${d.col * cw}px,${placeOf(d, d.total - d.rows + d.row) * rh}px)`;
  more(d);
}
// A question with numbered answers: each of them can be tapped.
function menuLines(d) {
  const out = new Map(), end = d.map.length;
  let chosen = -1;
  const at = (k) => bare(d.lines[d.map[k] - d.from] || '');
  for (let k = end - 1; k >= Math.max(0, end - 45); --k) {
    if (/^[\s│|]*[❯›▶>]\s*\d\.\s/.test(at(k))) { chosen = k; break; }
  }
  if (chosen < 0) return out;
  const found = (k) => { const m = /^[\s│|]*[❯›▶>]?\s*(\d)\.\s/.exec(at(k)); if (m) out.set(d.map[k], m[1]); };
  const digit = +/(\d)\./.exec(at(chosen))[1];
  for (let k = chosen; k >= Math.max(0, chosen - 4 * digit); --k) found(k);
  for (let k = chosen + 1; k < Math.min(end, chosen + 40); ++k) found(k);
  return out;
}

// Older lines: those that are not here yet, or those that only the agent has.
let wheeling = 0, settle = 0, touching = false, asked = -1;
function more(d) {
  if (term.scrollTop < 3 * term.clientHeight && d.from > d.origin && asked !== d.from) {
    asked = d.from;
    send(`MORE ${view} ${Math.max(d.origin, d.from - 600)}`);
  }
}
const WHEEL = {up: '\x1b[<64;5;5M', down: '\x1b[<65;5;5M'};
function wheel(way, count) {
  const d = docs.get(view);
  if (wheeling || !d || (d.flags & 3) !== 3) return;
  // Nothing moved: this is where its thread starts, or ends.
  wheeling = setTimeout(() => {
    wheeling = 0;
    if (way === 'up') d.end = d.seq;
    else { d.up = 0; follow(d); }
  }, 400);
  d.wheels = count;
  d.moved = 0;
  send('KEY ' + WHEEL[way].repeat(count));
}
function wheelCame(shift) {
  if (!wheeling || !shift) return;
  const d = docs.get(view);
  clearTimeout(wheeling);
  d.moved += Math.abs(shift);
  // The agent may move in steps.
  wheeling = setTimeout(() => {
    wheeling = 0;
    d.step = Math.max(1, d.moved / d.wheels);
    settled();
  }, 60);
}
// As far as leaves enough on the screen to see by how much it moved.
const reach = (d) => Math.max(5, Math.min(120, Math.floor((d.rows - 3 * term.clientHeight / rh) * .7 / (d.step || 6))));
function settled() {
  const d = docs.get(view);
  if (!d || touching) return;
  const room = term.clientHeight;
  if (pinned) return;
  if (term.scrollTop < room * 1.5 && d.end !== d.seq) wheel('up', reach(d));
  else if (d.up > 0 && d.height - term.scrollTop - room < room * 1.5) wheel('down', Math.min(reach(d), Math.ceil(d.up / (d.step || 2))));
}
// At the end it stays at the end.  Not when the agent has more below.
function follow(d) {
  const at = !(d.up > 0) && d.height - term.clientHeight - term.scrollTop < rh * 1.5;
  if (at !== pinned) { pinned = d.pinned = at; $('#latest').hidden = at; }
}
term.addEventListener('scroll', () => {
  const d = docs.get(view);
  if (!d || !d.epoch) return;
  follow(d);
  draw();
  clearTimeout(settle);
  settle = setTimeout(settled, 110);
}, {passive: true});
term.addEventListener('touchstart', () => { touching = true; }, {passive: true});
const lift = () => { touching = false; clearTimeout(settle); settle = setTimeout(settled, 140); };
term.addEventListener('touchend', lift, {passive: true});
term.addEventListener('touchcancel', lift, {passive: true});
function latest() {
  const d = docs.get(view);
  pinned = true;
  if (d) { d.pinned = true; if (d.up > 0) { clearTimeout(wheeling); wheeling = 0; wheel('down', 400); d.up = 0; } }
  $('#latest').hidden = true;
  paint();
}
$('#latest').onclick = latest;
term.addEventListener('click', (ev) => {
  const e = ev.target.closest('.line');
  if (e && e.key && !String(getSelection())) { key(e.key); ev.preventDefault(); }
});

// What is typed -------------------------------------------------------------------

// The agent has one screen.  It gets the width of the device that is used.
function mine() {
  const d = docs.get(view);
  if (d && d.cols !== cols) sendSize(true);
}
function key(s) { mine(); latest(); return send('KEY ' + s); }
const NAMED = {Escape: '\x1b', Enter: '\r', Tab: '\t', Backspace: '\x7f', ArrowUp: '\x1b[A', ArrowDown: '\x1b[B',
  ArrowRight: '\x1b[C', ArrowLeft: '\x1b[D', Home: '\x1b[H', End: '\x1b[F', PageUp: '\x1b[5~',
  PageDown: '\x1b[6~', Delete: '\x1b[3~', Insert: '\x1b[2~'};
function keyOf(ev) {
  if (ev.metaKey || ev.isComposing) return '';
  if (ev.key === 'Tab' && ev.shiftKey) return '\x1b[Z';
  if (ev.key === 'Enter' && (ev.shiftKey || ev.altKey)) return '\x1b\r';
  const arrow = {ArrowUp: 'A', ArrowDown: 'B', ArrowRight: 'C', ArrowLeft: 'D', Home: 'H', End: 'F'}[ev.key];
  const mod = (ev.shiftKey ? 1 : 0) + (ev.altKey ? 2 : 0) + (ev.ctrlKey ? 4 : 0);
  if (arrow && mod) return `\x1b[1;${mod + 1}${arrow}`;
  if (NAMED[ev.key]) return NAMED[ev.key];
  if ([...ev.key].length !== 1) return '';
  if (ev.ctrlKey && !ev.altKey) {
    const c = ev.key.toLowerCase().charCodeAt(0);
    if (c >= 97 && c <= 122) return String.fromCharCode(c - 96);
    return ev.key === ' ' ? '\0' : '';
  }
  return (ev.altKey && !ev.ctrlKey ? '\x1b' : '') + ev.key;
}
term.addEventListener('keydown', (ev) => {
  // Copying text stays copying.
  if (ev.ctrlKey && ev.key.toLowerCase() === 'c' && String(getSelection())) return;
  if (ev.ctrlKey && ev.key.toLowerCase() === 'v') return;
  const s = keyOf(ev);
  if (s) { ev.preventDefault(); key(s); }
});
term.addEventListener('paste', (ev) => {
  const s = ev.clipboardData.getData('text');
  ev.preventDefault();
  if (s) key('\x1b[200~' + s.replace(/\x1b/g, '') + '\x1b[201~');
});

const phone = matchMedia('(pointer:coarse)');
// Wait until "test" holds for what is on the screen of the agent.
const onFrame = new Set();
function until(test, ms) {
  return new Promise((done) => {
    const end = (v) => { onFrame.delete(look); clearTimeout(timer); done(v); };
    const look = () => { if (test()) end(true); };
    const timer = setTimeout(() => end(false), ms);
    onFrame.add(look);
    look();
  });
}
// What is at the prompt of the agent already, before the cursor.  Null when the
// cursor is not at a prompt.
function atPrompt(d) {
  if (!d || !d.on) return null;
  const at = d.total - d.rows + d.row - d.from, line = (i) => bare(d.lines[i] || '');
  const s = line(at), m = /^[\s│┃|]*[❯›>](?=\s|$)/.exec(s);
  if (m) {
    const from = Math.min(m[0].length + 1, d.col);
    return {n: d.col - from, text: s.slice(from, d.col), first: true};
  }
  // One of more lines.
  for (let i = at - 1; i >= Math.max(0, at - 20) && !RULE.test(line(i)); --i) {
    if (!/^[\s│┃|]*[❯›>](\s|$)/.test(line(i))) continue;
    const from = Math.min(/^[\s│┃|]*/.exec(s)[0].length, d.col);
    return {n: d.col - from, text: s.slice(from, d.col), first: false};
  }
  return null;
}
// A message goes to an empty prompt: what was there would become a part of it.
// It is not lost, it comes to the message box.
let failedText = '';
async function emptyPrompt() {
  const id = view, kept = [];
  for (let i = 0; i < 40; ++i) {
    const d = docs.get(id), p = atPrompt(d), sign = (q) => q && q.n + q.text + q.first;
    if (view !== id || !p || menuOf(d) || (!p.n && p.first)) break;
    if (p.n) kept.unshift(p.text);
    send('KEY ' + '\x7f'.repeat(p.n || 1));
    // The keys are in front of the message also when this does not show in time.
    if (!await until(() => sign(atPrompt(docs.get(id))) !== sign(p), 500)) break;
  }
  const was = kept.join('\n').trim();
  if (was && was[0] !== '/' && was !== failedText.trim() && view === id && !text.value) { text.value = was; grow(); }
  failedText = '';
}
let waiting = null;
function say(s) {
  if (!s.trim()) return false;
  if (waiting) { toast('The last message is still on its way'); return false; }
  if (!ready) { toast('Not connected to the computer', true); return false; }
  const me = waiting = {id: view, s, timer: setTimeout(() => said(me.id, '0'), 8000)};
  mine();
  latest();
  // After the message box was emptied: what was at the prompt goes there.
  setTimeout(async () => {
    await emptyPrompt();
    if (waiting !== me) return;
    if (!send(`SAY ${me.id} ${s}`)) said(me.id, '0');
  }, 0);
  return true;
}
function said(id, what) {
  if (what === 'loaded' || what === 'notloaded') {
    if (loading) {
      toast(what === 'loaded' ? (loading.name || 'The default agent') + ' goes on with this thread'
        : 'That agent did not start. The one before it goes on.', what !== 'loaded');
    }
    loading = null;
    return;
  }
  if (!waiting || waiting.id !== id) return;
  clearTimeout(waiting.timer);
  const was = waiting;
  waiting = null;
  if (what === '1') return;
  failedText = was.s;
  if (wanted) { wanted = null; if (sheetOf) closeDialog(); }
  // It is not lost.
  if (view === id && !text.value && was.s[0] !== '/') { text.value = was.s; grow(); }
  toast('The agent did not take it. Does it ask something? Answer that first.', true);
  lookAtMenu();
}
function saidLost() {
  loading = null;
  if (!waiting) return;
  clearTimeout(waiting.timer);
  waiting = null;
  toast('The connection broke. Look whether your last message arrived.', true);
}
function failed(why) {
  if (creating) {
    creating = false;
    const w = $('#dialog .why');
    if (w) { w.textContent = why; $('#dialog .main').disabled = false; return; }
  }
  loading = null;
  toast(why, true);
}
function grow() {
  text.style.height = 'auto';
  drawSend();
  text.style.height = text.value ? Math.min(text.scrollHeight + 2, innerHeight * .38) + 'px' : '';
}
text.addEventListener('input', grow);
// With nothing to send it stops an agent that works.
const stops = () => (byId(view) || {}).state === 2 && !text.value.trim();
function drawSend() {
  const b = $('#send'), on = stops();
  if (b.classList.contains('stop') === on) return;
  b.classList.toggle('stop', on);
  b.setAttribute('aria-label', on ? 'Stop the agent' : 'Send');
}
$('#say').onsubmit = (ev) => {
  ev.preventDefault();
  if (stops()) { key('\x1b'); toast('Stopping…'); return; }
  if (say(text.value)) { text.value = ''; grow(); }
};
text.addEventListener('keydown', (ev) => {
  if (ev.isComposing) return;
  if (ev.key === 'Enter' && !ev.shiftKey && (!phone.matches || ev.ctrlKey || ev.metaKey)) {
    ev.preventDefault();
    $('#say').requestSubmit();
  } else if (ev.key === 'Escape' || (!text.value && /^(Arrow(Up|Down|Left|Right)|Tab|PageUp|PageDown)$/.test(ev.key))) {
    // With nothing written these are for a menu of the agent.
    ev.preventDefault();
    key(keyOf(ev));
  } else if (ev.ctrlKey && ev.key === 'c' && !String(getSelection()) && text.selectionStart === text.selectionEnd) {
    ev.preventDefault();
    key('\x03');
  }
});

// Typing right into the agent: what the keyboard of a phone makes is compared
// with what was there, it may change a word that was typed before.
let had = '';
function setDirect(on) {
  app.classList.toggle('direct', on);
  direct.hidden = !on;
  text.hidden = on;
  direct.value = had = '';
  const b = $('#keys .abc');
  if (b) b.classList.toggle('on', on);
  if (on) direct.focus();
}
direct.addEventListener('input', () => {
  const now = direct.value;
  let p = 0;
  while (p < had.length && p < now.length && had[p] === now[p]) ++p;
  const s = '\x7f'.repeat([...had.slice(p)].length) + now.slice(p);
  had = now;
  if (s) key(s);
  if (had.length > 200) direct.value = had = '';
});
direct.addEventListener('keydown', (ev) => {
  if (ev.key === 'Backspace' && !had) { ev.preventDefault(); key('\x7f'); return; }
  if (ev.key.length > 1 && NAMED[ev.key] && ev.key !== 'Backspace') { ev.preventDefault(); key(keyOf(ev)); direct.value = had = ''; }
  else if (ev.ctrlKey && !ev.altKey) { const s = keyOf(ev); if (s && ev.key !== 'v') { ev.preventDefault(); key(s); } }
});

const KEYS = [['esc', '\x1b'], ['↑', '\x1b[A'], ['↓', '\x1b[B'], ['←', '\x1b[D'], ['→', '\x1b[C'], ['⏎', '\r'],
  ['abc', ''], ['tab', '\t'], ['⇧tab', '\x1b[Z'], ['space', ' '], ['^C', '\x03'], ['^O', '\x0f'], ['⌫', '\x7f']];
const NAMES = {'↑': 'Up', '↓': 'Down', '←': 'Left', '→': 'Right', '⏎': 'Enter', '⌫': 'Backspace', '⇧tab': 'Shift Tab',
  '^C': 'Control C', '^O': 'Control O', abc: 'Type into the agent', esc: 'Escape'};
for (const [name, s] of KEYS) {
  const b = el('button', s ? '' : 'abc', name);
  b.type = 'button';
  b.setAttribute('aria-label', NAMES[name] || name);
  // The keyboard of the phone stays as it is.
  b.onpointerdown = (ev) => ev.preventDefault();
  b.onclick = () => s ? key(s) : setDirect(!app.classList.contains('direct'));
  $('#keys').append(b);
}

// What an agent can do ---------------------------------------------------------------

const TOOLS = {
  claude: {
    chips: [['Model', '/model'], ['Reasoning', '/effort'], ['Context', contextSheet], ['Agent', agentSheet],
      ['Skills', skillSheet], ['Commands', commandSheet]],
    commands: [['/clear', 'Start a new conversation in this session'], ['/resume', 'Go on with an earlier conversation'],
      ['/compact', 'Make a summary of the conversation, to free context'], ['/rewind', 'Go back to an earlier point'],
      ['/context', 'What takes the room in the context window'], ['/autocompact', 'The size of the context window'],
      ['/usage', 'What is left of the plan'], ['/permissions', 'What the agent may do'],
      ['/mcp', 'The MCP servers'], ['/memory', 'The memory files'], ['/help', 'All commands']],
  },
  copilot: {
    chips: [['Model', '/model'], ['Context', () => say('/context')], ['Agent', '/agent'], ['Skills', skillSheet],
      ['Commands', commandSheet]],
    commands: [['/new', 'Start a new conversation'], ['/clear', 'Clear the conversation'],
      ['/resume', 'Go on with an earlier conversation'], ['/compact', 'Make a summary, to free context'],
      ['/context', 'What takes the room in the context window'], ['/usage', 'What this session used'],
      ['/mcp', 'The MCP servers'], ['/help', 'All commands']],
  },
};
const MENUS = new Set(['/resume', '/rewind', '/autocompact', '/permissions', '/mcp', '/memory']);
const toolsOf = () => TOOLS[(byId(view) || {}).agent];
function drawChips(r) {
  const t = r && TOOLS[r.agent], box = $('#chips');
  box.hidden = !r;
  box.replaceChildren(...(t ? t.chips : []).map(([name, what]) => {
    const b = el('button', '', name);
    b.type = 'button';
    b.onclick = () => typeof what === 'string' ? openMenu(name, what) : what();
    return b;
  }));
  modeChip = null;
  if (r && r.agent) {
    modeChip = el('button', '', 'Mode');
    modeChip.type = 'button';
    modeChip.onclick = modeSheet;
    box.prepend(modeChip);
    drawMode();
  }
  // For what cannot be tapped.
  const k = el('button', 'quiet', 'Keys');
  k.type = 'button';
  k.onclick = () => showKeys($('#keys').hidden);
  box.append(k);
}
function sheet(title, options, note, filter) {
  const d = openDialog(title, 'sheet'), box = el('div', 'opts');
  sheetOf = null;
  const fill = (want) => {
    const some = options.filter((o) => (o[0] + ' ' + o[1]).toLowerCase().includes(want));
    box.replaceChildren(...some.map(([name, what, act]) => {
      const b = el('button');
      b.type = 'button';
      b.append(el('b', '', name), el('span', '', what));
      b.onclick = () => { closeDialog(); act(); };
      return b;
    }));
    if (!some.length) box.append(el('p', '', note));
  };
  if (filter && options.length > 8) {
    const i = el('input', 'in');
    i.type = 'search';
    i.placeholder = 'Find';
    i.oninput = () => fill(i.value.trim().toLowerCase());
    d.append(i);
  }
  fill('');
  const body = el('div', 'body'), a = el('div', 'acts'), b = el('button', '', 'Close');
  b.type = 'button';
  b.onclick = closeDialog;
  body.append(box);
  a.append(b);
  d.append(body, a);
}
function commandSheet() {
  sheet('Commands', toolsOf().commands.map(([c, what]) => [c, what, () => MENUS.has(c) ? openMenu(c.slice(1), c) : say(c)]), '');
}
function contextSheet() {
  sheet('Context', [['Context window', 'Choose how large it can get', () => openMenu('Context window', '/autocompact')],
    ['What is in it', 'What takes the room now', () => say('/context')],
    ['Compact', 'Make a summary of the conversation, to free room', () => say('/compact')]], '');
}
let wantList = '', loading = null;
function agentSheet() { wantList = 'A'; send('LIST ' + view); }
function skillSheet() { wantList = 'S'; send('LIST ' + view); }
function takeList(id, rest) {
  const kind = wantList, seen = new Set();
  wantList = '';
  if (!kind || id && id !== view) return;
  const all = rest.split('\n').map((l) => l.split('\t')).filter((f) => f[0] === kind && !seen.has(f[1]) && seen.add(f[1]));
  if (kind === 'S') {
    sheet('Skills', all.map(([, name, what]) => ['/' + name, what || '', () => {
      // There may be something to say with it.
      setDirect(false);
      text.value = '/' + name + ' ';
      grow();
      text.focus();
    }]), 'No skills were found for this session.', true);
    return;
  }
  sheet('Load an agent', [['Default', 'The agent without a role', () => load('')]].concat(
    all.map(([, name, what]) => [name, what || '', () => load(name)])), '', true);
}
function load(name) {
  const r = byId(view);
  if (r && r.state === 2) { toast('The agent is working. Load another one when it is done.', true); return; }
  if (send(`LOAD ${view} ${name}`)) { loading = {name}; toast((name || 'The default agent') + ' starts…'); }
}
for (const [name, cmd] of [['Claude', 'claude'], ['Copilot', 'copilot'], ['Other', '']]) {
  const b = el('button', '', name);
  b.type = 'button';
  b.onclick = () => cmd ? send(`AGENT ${view} ${cmd}`) : ask({title: 'Start an agent', label: 'Command', yes: 'Start',
    done: (s) => { send(`AGENT ${view} ${s}`); closeDialog(); }});
  $('.pick').append(b);
}

// The mode of the agent ---------------------------------------------------------------
//
// The agents go from one mode to the next with Shift+Tab and show which one it is.
// So this works for all of them: press it until the one that was tapped is shown.

// Of each: what it is here, its name, what it does, and whether it is not always there.
const MODES = {
  claude: [['ask', 'Manual', 'Asks before it changes a file or runs a command'],
    ['edits', 'Accept edits', 'Changes files without asking'], ['plan', 'Plan', 'Looks and makes a plan, changes nothing'],
    ['free', 'Bypass permissions', 'Never asks', true], ['auto', 'Auto', 'Goes on by itself, risky actions are checked']],
  copilot: [['ask', 'Interactive', 'Asks before it does something'], ['plan', 'Plan', 'Makes a plan first'],
    ['pilot', 'Autopilot', 'Goes on by itself until it is done']],
  grok: [['ask', 'Normal', 'Asks before it does something'], ['plan', 'Plan', 'Makes a plan first'],
    ['auto', 'Auto-review', 'Goes on by itself, risky actions are checked'], ['free', 'Always-approve', 'Never asks']],
  gemini: [['free', 'YOLO', 'Never asks', true], ['ask', 'Manual', 'Asks before it does something'],
    ['edits', 'Auto-accept edits', 'Changes files without asking'], ['plan', 'Plan', 'Makes a plan first']],
  codex: [['ask', 'Default', 'Works on what you ask'], ['plan', 'Plan', 'Makes a plan first']],
  opencode: [['build', 'Build', 'Works on what you ask'], ['plan', 'Plan', 'Makes a plan first']],
};
const MODE_NAMES = {ask: 'Manual', edits: 'Accept edits', plan: 'Plan', auto: 'Auto', pilot: 'Autopilot', free: 'Never asks',
  locked: 'Don’t ask', build: 'Build'};
const ALONE = new Set(['free', 'pilot']);      // nobody is asked in these
const modesSeen = new Map();      // of each session and agent: {has, lacks, now}
let modeChip = null, switching = false;
const harness = () => (byId(view) || {}).agent || '';
function modeMemory() {
  const k = view + ' ' + harness();
  if (!modesSeen.has(k)) modesSeen.set(k, {has: new Set(), lacks: new Set(), now: ''});
  return modesSeen.get(k);
}
const modeName = (id) => ((MODES[harness()] || []).find((m) => m[0] === id) || [])[1] || MODE_NAMES[id] || '';
// What the agent has around its prompt, [lines, the one with the cursor].
function footOf(d) {
  const at = Math.max(0, d.on ? d.total - d.rows + d.row - d.from : d.lines.length - 6), from = Math.max(0, at - 12);
  return [d.lines.slice(from), at - from];
}
function modeNow() {
  const d = docs.get(view), m = modeMemory();
  if (!d || !d.lines || !d.lines.length || menuOf(d)) return m.now;
  const id = readMode(...footOf(d), harness());
  if (id) m.has.add(id);
  // Most show nothing for the one they start in.  Grok is only believed after it showed another.
  const plain = (MODES[harness()] || []).some((x) => x[0] === 'ask') && (harness() !== 'grok' || m.has.size);
  return m.now = id || (plain && d.on ? 'ask' : '');
}
function drawMode() {
  if (!modeChip) return;
  const name = modeName(modeNow()), s = name ? 'Mode: ' + name : 'Mode';
  if (modeChip.textContent !== s) modeChip.textContent = s;
  if (modeBox && modeBox.isConnected && !switching) fillModes();
}
let modeBox = null, modeLook = '';
function modeSheet() {
  text.blur();
  const d = openDialog('Mode', 'sheet'), body = el('div', 'body'), a = el('div', 'acts'), b = el('button', '', 'Close');
  sheetOf = null;
  modeBox = el('div', 'opts');
  modeLook = '';
  b.type = 'button';
  b.onclick = closeDialog;
  body.append(modeBox);
  a.append(b);
  d.append(body, a);
  fillModes();
}
function fillModes() {
  const now = modeNow(), m = modeMemory(), known = MODES[harness()] || [], doc = docs.get(view);
  const list = known.filter((x) => !x[3] || m.has.has(x[0]));
  for (const id of m.has) if (!list.some((x) => x[0] === id)) list.push([id, modeName(id), '']);
  // For one that is not known: what it says itself.
  const says = known.length && now || !doc || !doc.lines ? '' : doc.lines.slice(-4).map((l) => bare(l || '').trim()).filter((l) => l && !RULE.test(l)).join('\n');
  const look = JSON.stringify([now, list, [...m.lacks], says]);
  if (look === modeLook) return;
  modeLook = look;
  const add = (name, what, cls, act) => {
    const b = el('button', cls);
    b.type = 'button';
    b.append(el('b', '', name), el('span', '', what));
    b.onclick = () => { if (!switching) act(b); };
    modeBox.append(b);
  };
  modeBox.replaceChildren();
  for (const [id, name, what] of list) {
    add(name, m.lacks.has(id) ? 'Not offered in this session' : what, id === now ? 'now' : '', (b) => switchMode(id, b));
  }
  add('Next mode', 'The same as Shift+Tab', 'fold', nextMode);
  if (says) modeBox.append(el('p', 'says', says));
}
function maySwitch() {
  const why = !ready ? 'Not connected to the computer' : menuOf(docs.get(view)) ? `${agentName()} asks something. Answer that first.`
    : waiting ? 'The last message is still on its way' : '';
  if (why) toast(why, true);
  return !why;
}
// Where the next press goes, as far as that is known.
function modeAfter(id) {
  const m = modeMemory(), all = (MODES[harness()] || []).filter((x) => (!x[3] || m.has.has(x[0])) && !m.lacks.has(x[0]));
  const i = all.findIndex((x) => x[0] === id);
  return i < 0 ? '' : all[(i + 1) % all.length][0];
}
async function nextMode(b) {
  if (!maySwitch()) return;
  const id = view, was = modeNow();
  switching = true;
  b.classList.add('doing');
  send('KEY \x1b[Z');
  await until(() => view !== id || modeNow() !== was || menuOf(docs.get(view)), 700);
  switching = false;
  b.classList.remove('doing');
  if (view === id && menuOf(docs.get(id)) && modeBox.isConnected) closeDialog();
  drawMode();
}
async function switchMode(want, b) {
  if (modeNow() === want) { closeDialog(); return; }
  if (!maySwitch()) return;
  const id = view, m = modeMemory(), start = modeNow(), here = () => view === id, asks = () => here() && menuOf(docs.get(id));
  const works = () => (byId(id) || {}).state === 2;
  let why = '', done = false;
  switching = true;
  b.classList.add('doing');
  for (let n = 0; n < 9 && here() && ready && !asks(); ++n) {
    const now = modeNow();
    if (now === want) {
      // It has to stay.
      await until(() => !here() || modeNow() !== want, 150);
      if (here() && modeNow() === want) { done = true; break; }
      continue;
    }
    if (n && now === start) { m.lacks.add(want); why = `${agentName()} does not offer “${modeName(want)}” in this session.`; break; }
    const next = modeAfter(now);
    // Something could be done without a question in that moment.
    if (works() && next !== want && ALONE.has(next)) {
      why = `The way there goes through “${modeName(next)}”. Wait until ${agentName()} is done, or stop it first.`;
      break;
    }
    send('KEY \x1b[Z');
    if (!await until(() => !here() || asks() || modeNow() !== now, 1200)) {
      why = `${agentName()} did not show another mode. Try “Next mode”, or “Keys” to see its screen.`;
      break;
    }
  }
  switching = false;
  b.classList.remove('doing');
  if (done) m.lacks.delete(want);
  if (here()) {
    drawMode();
    // It wants to know something first: that comes up now.
    if ((done || asks()) && modeBox.isConnected) closeDialog();
    if (done) toast(`${agentName()}: ${modeName(want)}`);
    else if (!asks()) toast(why || `${agentName()} is still in “${modeName(modeNow()) || 'another mode'}”.`, true);
  }
}

// A menu of the agent, to tap ------------------------------------------------------
//
// It is the menu of the agent that is used: a tap moves the mark in it, and only
// when the mark is seen at the right place it is chosen.

let sheetOf = null;      // the menu that the dialog shows, {sign, own}
let wanted = null;       // one that was asked for and is not there yet
let hushed = '';         // one to leave alone until it is asked for
let acting = null, gone = 0, forNew = false;
function menuOf(d) {
  if (!d || !d.map) return null;
  if (d.menu === undefined) d.menu = readMenu(d.map.slice(-160).map((i) => d.lines[i - d.from]));
  return d.menu;
}
const agentName = () => ({claude: 'Claude', copilot: 'Copilot', grok: 'Grok', gemini: 'Gemini', codex: 'Codex', opencode: 'OpenCode'}[(byId(view) || {}).agent] || 'The agent');
function openMenu(name, cmd) {
  const d = docs.get(view);
  if (wanted) return;
  if (waiting) { toast('The last message is still on its way'); return; }
  text.blur();
  const w = wanted = {name, old: '', timer: 0};
  const box = openDialog(name, 'sheet');
  sheetOf = {sign: '', own: true};
  const body = el('div', 'body'), a = el('div', 'acts'), stop = el('button', '', 'Cancel');
  stop.type = 'button';
  stop.onclick = closeDialog;
  body.append(el('p', 'busy', `Asking ${agentName()}…`));
  a.append(stop);
  box.append(body, a);
  w.timer = setTimeout(() => {
    if (wanted !== w) return;
    wanted = null;
    closeDialog();
    toast(`${agentName()} did not open this. Look at its screen.`, true);
  }, 9000);
  (async () => {
    // One menu at a time.
    if (menuOf(d)) { send('KEY \x1b'); await until(() => !menuOf(docs.get(view)), 800); }
    if (wanted === w && !say(cmd)) { wanted = null; closeDialog(); }
  })();
}
// Called for each frame: is there a menu, and is it the one that is shown?
function lookAtMenu() {
  const d = docs.get(view), m = view ? menuOf(d) : null, bar = $('#ask');
  clearTimeout(gone);
  if (!m) {
    bar.hidden = true;
    hushed = '';
    // It may only be drawn again.
    if (sheetOf && !wanted) gone = setTimeout(() => { if (sheetOf && !wanted && !menuOf(docs.get(view))) { sheetOf.over = true; closeDialog(); } }, 180);
    return;
  }
  if (sheetOf) {
    if (wanted) { clearTimeout(wanted.timer); wanted = null; }
    drawMenu(m);
    return;
  }
  const busy = dialog.open || app.classList.contains('drawer') || text.value || app.classList.contains('direct') || !$('#keys').hidden;
  if (hushed !== m.sign && !busy) { showMenu(false); return; }
  $('b', bar).textContent = m.title || 'A question';
  bar.hidden = false;
}
function showMenu(own) {
  const m = menuOf(docs.get(view));
  if (!m) return;
  $('#ask').hidden = true;
  openDialog(m.title, 'sheet');
  sheetOf = {sign: '', own};
  sheetOf.since = performance.now();
  drawMenu(m);
}
$('#ask').onclick = () => { hushed = ''; showMenu(false); };
const lookOf = (m) => JSON.stringify([m.sign, m.on, m.step, m.text, m.above, m.below, m.items.map((i) => [i.now, i.check, i.desc])]);
function drawMenu(m) {
  const look = lookOf(m);
  if (sheetOf.look === look) return;
  const old = $('.body', dialog), top = old && (sheetOf.sign === m.sign || sheetOf.keep) ? old.scrollTop : 0, find = $('.in.find', dialog);
  const typed = $('.in.say', dialog);
  // Somebody writes in it.
  if (typed && sheetOf.sign === m.sign && typed.value) return;
  const want = find && sheetOf.sign === m.sign ? find.value : '', had = find && document.activeElement === find;
  sheetOf.keep = false;
  sheetOf.look = look;
  sheetOf.sign = m.sign;
  dialog.replaceChildren(el('h2', '', m.title || 'A question'));
  // All of it scrolls, only the title and the buttons stay.
  const body = el('div', 'body');
  if (m.text.length) {
    const t = el('div', 'about');
    for (const s of m.text) t.append(el('p', '', m.items.length && /\n {2,}|[{};=]/.test(s) ? s : s.replace(/\n/g, ' ')));
    body.append(t);
  }
  const box = el('div', 'opts');
  // A scale goes up to the right, here the highest is at the top.
  const order = m.items.map((it, i) => [it, i]);
  if (m.across) order.reverse();
  const fill = (s) => box.replaceChildren(...order
    .filter(([it]) => (it.label + ' ' + it.desc).toLowerCase().includes(s)).map(([it, i]) => {
      const b = el('button', it.now ? 'now' : '');
      b.type = 'button';
      if (it.check !== null) { b.classList.add('check'); b.classList.toggle('now', it.check); b.setAttribute('aria-pressed', it.check); }
      if (it.fold) b.classList.add('fold');
      b.append(el('b', '', it.label), el('span', '', it.desc));
      if (acting && acting.sign === m.sign && acting.i === i) b.classList.add('doing');
      b.onclick = () => tapped(m, i, b);
      return b;
    }));
  if (m.items.length > 12) {
    const f = el('input', 'in find');
    f.type = 'search'; f.placeholder = 'Find'; f.value = want;
    f.oninput = () => fill(f.value.trim().toLowerCase());
    dialog.append(f);
    if (had) setTimeout(() => f.focus(), 0);
  }
  fill(want.trim().toLowerCase());
  // The agent shows a part: go on in its list.
  const rest = (name, k, n) => {
    const b = el('button', 'fold rest' + (k === '\x1b[A' ? ' up' : ''));
    b.type = 'button';
    b.append(el('b', '', name));
    b.onclick = () => { if (acting) return; if (k === '\x1b[B') sheetOf.keep = true; b.classList.add('doing'); send('KEY ' + k.repeat(Math.max(1, n))); };
    return b;
  };
  const room = Math.max(1, m.items.length - 1);
  if (m.above) box.prepend(rest('Show the ones before', '\x1b[A', m.on + room));
  if (m.below) box.append(rest('Show the next ones', '\x1b[B', m.items.length - 1 - m.on + room));
  if (m.items.length) body.append(box);
  dialog.append(body);
  if (m.step) {
    const st = el('div', 'step');
    for (const [sign, k, name, can] of [['−', '\x1b[D', 'Less', m.step.less], ['', '', '', 1], ['+', '\x1b[C', 'More', m.step.more]]) {
      if (!k) { const v = el('div'); if (m.step.name) v.append(el('span', '', m.step.name)); v.append(el('b', '', m.step.value)); st.append(v); continue; }
      const b = el('button', '', sign);
      b.type = 'button'; b.disabled = !can; b.setAttribute('aria-label', name);
      b.onclick = () => send('KEY ' + k);
      st.append(b);
    }
    body.append(st);
  }
  if (m.once) {
    const l = el('label', 'new-too'), c = el('input');
    c.type = 'checkbox'; c.checked = forNew;
    c.onchange = () => { forNew = c.checked; };
    l.append(c, el('span', '', 'Use it for new sessions too'));
    dialog.append(l);
  }
  const a = el('div', 'acts');
  const add = (name, cls, act) => { const b = el('button', cls, name); b.type = 'button'; b.onclick = act; a.append(b); };
  if (!m.items.length && !m.step) {
    body.append(el('p', '', 'This one needs the keys.'));
    add('Show the keys', 'main', () => { hushed = m.sign; closeDialog(); showKeys(true); });
  } else if (!sheetOf.own) add('Not now', '', closeDialog);
  add(sheetOf.own ? 'Cancel' : 'Cancel it', '', () => { sheetOf.own = true; closeDialog(); });
  if (m.step) add('Apply', 'main', () => send('KEY ' + (m.once && !forNew ? 's' : '\r')));
  dialog.append(a);
  body.scrollTop = top;
  const now = $('.now', box);
  if (now && !top && !sheetOf.seen) now.scrollIntoView({block: 'center'});
  sheetOf.seen = true;
}
const WRITES = /^(type (something|here|your)|other\b.{0,3}$)/i;
async function tapped(m, i, b) {
  // It came up under a finger that was going to do something else.
  if (acting || (sheetOf && performance.now() - (sheetOf.since || 0) < 350)) return;
  const it = m.items[i];
  if (WRITES.test(it.label) && !$('.in.say', dialog)) {
    const f = el('input', 'in say');
    f.type = 'text'; f.placeholder = 'Your answer'; f.enterKeyHint = 'send';
    f.onkeydown = (ev) => { if (ev.key === 'Enter' && !ev.isComposing && f.value.trim()) { ev.preventDefault(); const s = f.value; f.value = ''; act(m, i, b, s); } };
    b.after(f);
    f.focus();
    return;
  }
  act(m, i, b);
}
async function act(m, i, b, words) {
  const id = view, me = acting = {sign: m.sign, i}, label = m.items[i].label;
  b.classList.add('doing');
  const now = () => { const q = view === id ? menuOf(docs.get(id)) : null; return q && q.sign === m.sign ? q : null; };
  let ok = false;
  for (let tries = 0; tries < m.items.length + 4; ++tries) {
    const q = now();
    if (!q) break;
    // The mark may be at the line to search in, above the list.
    if (q.on < 0) { if (tries) break; send('KEY \x1b[B'); await until(() => { const r = now(); return !r || r.on >= 0; }, 500); continue; }
    const d = i - q.on, seq = q.on;
    if (!d) { ok = true; break; }
    const k = m.across ? (d > 0 ? '\x1b[C' : '\x1b[D') : d > 0 ? '\x1b[B' : '\x1b[A';
    // All at once, and when that was not right one by one.
    send('KEY ' + k.repeat(tries ? 1 : Math.abs(d)));
    if (!tries && Math.abs(d) > 1) await until(() => { const r = now(); return !r || r.on === i; }, 250);
    else if (!await until(() => { const r = now(); return !r || r.on !== seq; }, 500)) break;
  }
  if (acting === me) acting = null;
  const q = now();
  if (!ok || !q || q.on !== i) {
    b.classList.remove('doing');
    if (view !== id) return;
    toast(`${agentName()} did not go to “${label}”. Nothing was chosen.`, true);
    if (sheetOf && q) { sheetOf.look = ''; drawMenu(q); }
    return;
  }
  if (words) send('KEY ' + words.replace(/[\x00-\x1f]/g, ' '));
  if (words) await until(() => false, 120);
  // "More models" is not a choice, it opens with Enter only.
  const fold = m.items[i].fold, was = lookOf(q);
  if (sheetOf) { sheetOf.picked = fold ? '' : label; sheetOf.keep = fold; }
  send('KEY ' + (m.once && !forNew && !fold ? 's' : '\r'));
  // It never waits for an agent that does not do anything.
  if (await until(() => { const r = now(); return !r || lookOf(r) !== was; }, 2500) || view !== id) return;
  toast(`${agentName()} did not do anything with “${label}”. “Keys” shows its own screen.`, true);
  if (sheetOf) { sheetOf.picked = ''; sheetOf.keep = false; sheetOf.look = ''; drawMenu(now() || q); }
}
function showKeys(on) {
  $('#keys').hidden = !on;
  if (!on) setDirect(false);
  const k = $('#chips .quiet');
  if (k) k.classList.toggle('on', on);
}

// The changes and the files -----------------------------------------------------------
//
// Only to look at.  The computer is lookups for the changes of a session and for one
// directory at a time, and only while the list is in sight.

let tab = 'sessions';
const looks = new Map();      // of each session: {diff, dirs, open, shut}
const lookups = new Map();      // what is on its way: {sock, timer}
const WAIT = 20000;
const lookId = () => byId(view) ? view : table.length ? table[0].id : 0;
function looksOf(id) {
  if (!looks.has(id)) looks.set(id, {diff: null, dirs: new Map(), open: new Set(), shut: new Set(), bad: new Set()});
  return looks.get(id);
}
const panelSeen = () => app.classList.contains('drawer') || matchMedia('(min-width:821px)').matches;
function askFor(what) {
  const was = lookups.get(what);
  if (was && was.sock === ws) return;
  if (was) clearTimeout(was.timer);
  if (!send(what)) { lookups.delete(what); return; }
  lookups.set(what, {sock: ws, timer: setTimeout(() => { lookups.delete(what); lookFailed(what); }, WAIT)});
}
function answered(what) {
  const a = lookups.get(what);
  if (!a) return false;
  clearTimeout(a.timer);
  lookups.delete(what);
  return true;
}
function lookFailed(what) {
  const [, kind, id, path] = /^(\w+) (\d+) ?(.*)$/s.exec(what), k = looks.get(+id);
  if (kind === 'FILE') { fileFailed(what, 'The computer did not send it in time.'); return; }
  if (!k || kind === 'COLOR') return;
  if (kind === 'DIFF') { if (!k.diff) k.diff = {files: [], base: '', why: 'late'}; } else k.bad.add(path);
  drawLook();
}
// Ask again for what is shown.  What is there stays until the answer comes.
function lookNow() {
  const id = lookId();
  clearTimeout(soon);
  soon = 0;
  if (tab !== 'sessions' && id && ready && panelSeen()) {
    askFor('DIFF ' + id);
    if (tab === 'files') {
      const k = looksOf(id);
      for (const dir of ['', ...k.open]) askFor(`DIR ${id} ${dir}`);
    }
  }
  drawLook();
}
let soon = 0;
function lookSoon() { if (!soon) soon = setTimeout(lookNow, 700); }
function setTab(name) {
  tab = name;
  for (const b of document.querySelectorAll('.tabs [data-tab]')) b.setAttribute('aria-selected', b.dataset.tab === name);
  $('#panel').hidden = name !== 'sessions';
  $('#look').hidden = name === 'sessions';
  $('#tree').scrollTop = 0;
  $('#tree').sign = '';
  lookNow();
}
for (const b of document.querySelectorAll('.tabs [data-tab]')) b.onclick = () => setTab(b.dataset.tab);

function takeLook(head, rest) {
  const m = /^(\w) (\d+) ?(.*)$/s.exec(head), id = +m[2], k = looksOf(id);
  answered(m[1] === 'D' ? 'DIFF ' + id : `DIR ${id} ${m[3]}`);
  const all = rest.split('\0');
  all.pop();
  const whole = all[all.length - 1] === '.';
  if (whole) all.pop();
  if (m[1] === 'L') {
    k.bad.delete(m[3]);
    if (!whole && (!all.length || all[0] === '!')) { k.bad.add(m[3]); k.dirs.delete(m[3]); k.open.delete(m[3]); }
    else {
      k.dirs.set(m[3], {cut: !whole, all: all.map((s) => ({dir: s[0] === 'd', name: s.slice(1)}))
        .sort((a, b) => b.dir - a.dir || a.name.localeCompare(b.name, undefined, {sensitivity: 'base'}))});
    }
  } else if (all[0] === '!' || (!whole && !all.length)) k.diff = {files: [], base: '', why: all.length ? 'nogit' : 'late'};
  else {
    const base = all.shift().slice(1), sep = all.indexOf('='), counts = new Map();
    for (const s of sep < 0 ? [] : all.slice(sep + 1)) {
      const f = s.split('\t');
      if (f.length > 2) counts.set(f.slice(2).join('\t'), [f[0], f[1]]);
    }
    k.diff = {why: '', base, cut: !whole, files: (sep < 0 ? all : all.slice(0, sep)).filter((s) => s[0] !== '!').map((s) => {
      const x = s[0], y = s[1], path = s.slice(3), n = counts.get(path) || [];
      const letter = x === '?' ? '?' : x === 'A' ? 'A' : x === 'D' || y === 'D' ? 'D' : y === ' ' ? x : y;
      return {path, letter, added: n[0], deleted: n[1]};
    })};
  }
  drawLook();
}

// The rows of the tree, as the explorers of aVim have them.
function diffRows(k) {
  const root = {dirs: new Map(), files: [], n: 0}, rows = [];
  for (const f of k.diff.files) {
    const parts = f.path.split('/'), name = parts.pop();
    // A repository in this one ends in a slash.
    if (!name) { root.files.push({...f, name: f.path}); ++root.n; continue; }
    let d = root;
    ++d.n;
    for (const p of parts) {
      if (!d.dirs.has(p)) d.dirs.set(p, {dirs: new Map(), files: [], n: 0});
      d = d.dirs.get(p);
      ++d.n;
    }
    d.files.push({...f, name});
  }
  const sorted = (a) => a.sort((x, y) => x.localeCompare(y, undefined, {sensitivity: 'base'}));
  const add = (d, base, deep) => {
    for (const name of sorted([...d.dirs.keys()])) {
      const path = base + name, e = d.dirs.get(name), open = !k.shut.has(path);
      rows.push({dir: true, path, name, deep, open, n: e.n});
      if (open) add(e, path + '/', deep + 1);
    }
    for (const f of d.files.sort((x, y) => x.name.localeCompare(y.name, undefined, {sensitivity: 'base'}))) rows.push({...f, deep});
  };
  add(root, '', 0);
  return rows;
}
function fileRows(k) {
  const rows = [], state = new Map();
  // The paths of git start at the repository, those of the files where the session is.
  for (const f of k.diff ? k.diff.files : []) state.set(f.path, f);
  const below = k.diff ? k.diff.base : '';
  const add = (dir, deep) => {
    const d = k.dirs.get(dir);
    if (!d) { rows.push({wait: true, deep}); return; }
    for (const e of d.all) {
      const path = dir ? dir + '/' + e.name : e.name, open = e.dir && k.open.has(path), f = state.get(below + path);
      rows.push(e.dir ? {dir: true, path, name: e.name, deep, open, bad: k.bad.has(path)}
        : {path, name: e.name, deep, letter: f ? f.letter : '', added: f && f.added, deleted: f && f.deleted});
      if (open) add(path, deep + 1);
    }
    if (d.cut) rows.push({note: 'There are more than can be shown.', deep});
    else if (!d.all.length) rows.push({note: dir ? 'Empty' : 'There are no files here.', deep});
  };
  add('', 0);
  return rows;
}
const MANY = 1500;
function drawLook() {
  const id = lookId(), r = byId(id), k = looks.get(id), n = $('.tabs [data-tab=diff] i');
  n.hidden = !(k && k.diff && k.diff.files.length);
  if (!n.hidden) n.textContent = k.diff.files.length > 999 ? '999+' : k.diff.files.length;
  if (tab === 'sessions' || !r) return;
  const head = $('#look .of'), box = $('#tree'), dot = $('.dot', head);
  dot.dataset.s = r.state;
  dot.style.setProperty('--c', accent(r));
  $('b', head).textContent = r.name;
  const have = k && (tab === 'diff' ? k.diff : k.dirs.get('') || k.bad.has(''));
  const busy = [...lookups.keys()].some((s) => s === 'DIFF ' + id || s.startsWith(`DIR ${id} `));
  $('.spin', head).hidden = !busy || !have;
  const files = k && k.diff ? k.diff.files : [];
  $('span', head).textContent = tab === 'diff' && have && !k.diff.why ? files.length === 1 ? '1 file' : files.length + ' files' : '';
  let rows = [], say = null;
  if (!have) say = ['', 'Loading…', true];
  else if (tab === 'diff') {
    if (k.diff.why === 'nogit') say = ['No repository', 'This session is not in a git repository.'];
    else if (k.diff.why) say = ['That took too long', 'The computer did not send the changes.', false, true];
    else if (!files.length) say = ['No changes', 'What the agent changes comes here.'];
    else rows = diffRows(k);
  } else if (!k.dirs.get('')) say = ['That did not work', 'The files of this session could not be read.', false, true];
  else rows = fileRows(k);
  const cut = rows.length > MANY || (tab === 'diff' && have && k.diff.cut);
  const look = JSON.stringify([id, tab, rows.length > MANY ? rows.slice(0, MANY) : rows, say, cut]);
  // A finger may be on it: it is only made again when it is different.
  if (box.sign === look) return;
  box.sign = look;
  if (say) {
    const d = el('div', 'say-it');
    if (say[2]) d.append(el('i', 'spin'));
    if (say[0]) d.append(el('b', '', say[0]));
    d.append(el('p', '', say[1]));
    if (say[3]) { const b = el('button', '', 'Try again'); b.type = 'button'; b.onclick = () => { if (tab === 'diff') k.diff = null; k.bad.clear(); lookNow(); }; d.append(b); }
    box.replaceChildren(d);
    return;
  }
  box.replaceChildren(...rows.slice(0, MANY).map((w) => treeRow(id, k, w)));
  if (cut) box.append(el('p', 'note', 'There are more than can be shown.'));
}
const LETTER = {M: 'Changed', A: 'Added', D: 'Deleted', '?': 'New', U: 'In conflict', T: 'Changed', R: 'Renamed', C: 'Copied'};
function treeRow(id, k, w) {
  if (w.wait || w.note) {
    const e = el(w.wait ? 'div' : 'p', 'note');
    e.style.setProperty('--deep', w.deep);
    if (w.wait) e.append(el('i', 'spin')); else e.textContent = w.note;
    return e;
  }
  const b = el('button', w.dir ? 'tr dir' : 'tr');
  b.type = 'button';
  b.style.setProperty('--deep', w.deep);
  if (w.dir) {
    b.append(svg('M9 6l6 6-6 6'), el('b', '', w.name));
    b.setAttribute('aria-expanded', w.open);
    if (w.n) b.append(el('u', '', w.n));
    if (w.bad) b.append(el('em', 'd', 'not readable'));
    b.onclick = () => {
      if (tab === 'diff') { if (!k.shut.delete(w.path)) k.shut.add(w.path); }
      else if (!k.open.delete(w.path)) { k.open.add(w.path); askFor(`DIR ${id} ${w.path}`); }
      drawLook();
    };
    return b;
  }
  const l = el('i', 'le', w.letter || '');
  l.dataset.l = w.letter || '';
  if (w.letter) l.setAttribute('aria-label', LETTER[w.letter] || 'Changed');
  b.append(l, el('b', '', w.name));
  if (+w.added) b.append(el('em', '', '+' + w.added));
  if (+w.deleted) b.append(el('em', 'd', '−' + w.deleted));
  b.onclick = () => openFile(id, tab === 'diff' ? 'D' : 'F', w);
  return b;
}

// One file, in a sheet.
let fileOf = null;            // {what, whole}
function openFile(id, mode, w) {
  const d = openDialog(w.path.split('/').pop() || w.path, 'sheet file'), body = el('div', 'body'), a = el('div', 'acts'), b = el('button', '', 'Close');
  const p = el('div', 'where'), slash = w.path.lastIndexOf('/');
  p.append(el('span', '', slash > 0 ? w.path.slice(0, slash) : '/'));
  if (+w.added) p.append(el('em', '', '+' + w.added));
  if (+w.deleted) p.append(el('em', 'd', '−' + w.deleted));
  b.type = 'button';
  b.onclick = closeDialog;
  a.append(b);
  d.append(p, body, a);
  fileOf = {what: `FILE ${id} ${mode} ${w.path}`, mode, body};
  loadFile();
}
function loadFile() {
  const d = el('div', 'say-it');
  d.append(el('i', 'spin'), el('p', '', 'Loading…'));
  fileOf.body.replaceChildren(d);
  askFor(fileOf.what);
  if (!lookups.has(fileOf.what)) fileFailed(fileOf.what, 'Not connected to the computer.');
}
function fileFailed(what, why) {
  if (!fileOf || fileOf.what !== what) return;
  const d = el('div', 'say-it'), b = el('button', '', 'Try again');
  b.type = 'button';
  b.onclick = loadFile;
  d.append(el('b', '', 'Not loaded'), el('p', '', why), b);
  fileOf.body.replaceChildren(d);
}
const WHY = {binary: ['Not a text file', 'It can only be opened on the computer.'], large: ['Too large', 'It can only be opened on the computer.'],
  gone: ['No longer there', 'The file was deleted or moved.'], no: ['Cannot be shown', 'This is not a file in the directory of the session.']};
// The lines: [sign, number, text].
function readFile(kind, s) {
  const all = s.split('\n'), out = [];
  if (all[all.length - 1] === '') all.pop();
  if (kind !== 'diff') return all.map((t, i) => [kind === 'new' ? '+' : ' ', i + 1, t]);
  let n = 0;
  for (const t of all) {
    const c = t[0], m = c === '@' && /^@@ -\d+(?:,\d+)? \+(\d+)/.exec(t);
    if (m) n = Math.max(1, +m[1]);
    else if (c === '-') out.push(['-', '', t.slice(1)]);
    else if (c === '+' || c === ' ' || t === '') out.push([c || ' ', n++, t.slice(1)]);
  }
  return out;
}
// Changes with some lines around them, and how many are left out in between.
function foldLines(all) {
  const near = new Uint8Array(all.length), out = [];
  all.forEach((l, i) => { if (l[0] !== ' ') near.fill(1, Math.max(0, i - 3), i + 4); });
  for (let i = 0; i < all.length;) {
    let j = i;
    while (j < all.length && !near[j]) ++j;
    if (j - i > 4) out.push({fold: all.slice(i, j)}); else for (let k = i; k < j; ++k) out.push(all[k]);
    for (i = j; i < all.length && near[i]; ++i) out.push(all[i]);
  }
  return out;
}
const PART = 300, LONG = 4000;
function fileLine(l) {
  if (l.fold) {
    const b = el('button', 'fold-line');
    b.type = 'button';
    const name = () => { b.textContent = l.fold.length === 1 ? '1 line without changes' : l.fold.length + ' lines without changes'; };
    name();
    b.onclick = () => {
      b.before(...l.fold.splice(0, PART).map(fileLine));
      if (l.fold.length) name(); else b.remove();
    };
    return b;
  }
  const e = el('div', l[0] === '+' ? 'ln add' : l[0] === '-' ? 'ln del' : 'ln'), t = l[2].replace(/\r$/, '');
  e.append(el('i', '', l[1]), el('span', '', t.length > LONG ? t.slice(0, LONG) + ' …' : t));
  // The colors are those of the file as it is now, as in the panel of aVim.
  if (l[0] !== '-') { e.line = l[1]; e.text = t; paintLine(e); }
  return e;
}
// "4 7a 3": the number of characters, and how many of them have which color.
function paintLine(e) {
  const c = fileOf && fileOf.colors, row = c && c.rows[e.line - 1];
  if (!row) return;
  const parts = row.split(' '), t = e.text;
  // It was written again in between.
  if (parts.length < 2 || +parts[0] !== t.length || t.length > LONG) return;
  const out = [];
  let at = 0;
  for (const p of parts.slice(1)) {
    const n = parseInt(p, 10), color = c.colors[p.charCodeAt(p.length - 1) - 97], s = t.slice(at, at + n);
    at += n;
    if (!color) { out.push(s); continue; }
    const b = el('b', '', s);
    b.style.color = color.slice(0, 7);
    if (color[7]) b.style.fontWeight = 700;
    out.push(b);
  }
  out.push(t.slice(at));
  e.lastChild.replaceChildren(...out);
}
function takeColors(head, rest) {
  const what = 'FILE ' + head.slice(2), rows = rest.split('\n'), last = rows.findIndex((r) => r[0] === '=');
  answered('COLOR ' + head.slice(2));
  // Without them it is still a file to read.
  if (!fileOf || fileOf.what !== what || last < 0) return;
  fileOf.colors = {rows: rows.slice(0, last), colors: rows[last].slice(1).split(' ').filter((c) => /^#[0-9a-f]{6}b?$/i.test(c))};
  for (const e of fileOf.body.querySelectorAll('.ln')) if (e.line) paintLine(e);
}
function takeFile(head, rest) {
  const what = 'FILE ' + head.slice(2);
  answered(what);
  if (!fileOf || fileOf.what !== what) return;
  const nl = rest.indexOf('\n'), first = nl < 0 ? '' : rest.slice(0, nl), cut = first.endsWith('+'), kind = first.replace('+', '');
  if (!kind) { fileFailed(what, 'The computer could not read it.'); return; }
  const body = fileOf.body;
  if (WHY[kind]) {
    const d = el('div', 'say-it');
    d.append(el('b', '', WHY[kind][0]), el('p', '', WHY[kind][1]));
    body.replaceChildren(d);
    return;
  }
  const all = readFile(kind, rest.slice(nl + 1)), rows = kind === 'diff' && fileOf.mode === 'D' ? foldLines(all) : all;
  const code = el('div', 'code'), end = el('div', 'end');
  code.style.setProperty('--wide', String(all.length).length + 'ch');
  code.style.fontSize = font + 'px';
  // Tabs next to spaces only line up when they are as wide as Vim has them.
  if (all.some((l) => l[2][0] === '\t') && all.some((l) => l[2].startsWith('    '))) code.style.tabSize = 8;
  code.append(end);
  body.replaceChildren(code);
  if (!rows.length) { const d = el('div', 'say-it'); d.append(el('b', '', 'Empty'), el('p', '', 'There is nothing in this file.')); body.replaceChildren(d); return; }
  // A long file is made while it is scrolled.
  let at = 0;
  const more = () => {
    end.before(...rows.slice(at, at + PART).map(fileLine));
    at += PART;
    if (at < rows.length) return;
    io.disconnect();
    if (cut) end.append(el('p', 'note', 'The file is longer. This is the first part.'));
  };
  const io = new IntersectionObserver((es) => {
    if (!es.some((e) => e.isIntersecting)) return;
    more();
    // Once more when that was not enough to fill it.
    if (at < rows.length) { io.unobserve(end); io.observe(end); }
  }, {root: body, rootMargin: '1200px 0px'});
  more();
  if (at < rows.length) io.observe(end);
  // The text first, the colors come after it.
  fileOf.colors = null;
  if (all.some((l) => l[0] !== '-')) askFor('COLOR' + what.slice(4));
}

// Dialogs ------------------------------------------------------------------------------

const dialog = $('#dialog');
function openDialog(title, cls) {
  sheetOf = fileOf = null;
  dialog.replaceChildren(el('h2', '', title));
  dialog.className = cls || '';
  if (!dialog.open) dialog.showModal();
  return dialog;
}
function closeDialog() { if (dialog.open) dialog.close(); }
dialog.addEventListener('click', (ev) => { if (ev.target === dialog) closeDialog(); });
dialog.addEventListener('close', () => {
  creating = false;
  // Another one was opened at once.
  if (dialog.open) return;
  fileOf = null;
  const was = sheetOf, m = menuOf(docs.get(view));
  sheetOf = null;
  if (!was) return;
  if (wanted) { clearTimeout(wanted.timer); wanted = null; hushed = '*'; }
  if (was.picked && was.over) toast(was.picked);
  if (!m || was.over) return;
  // One that was opened from here is closed again, a question stays.
  if (was.own) send('KEY \x1b');
  hushed = m.sign;
  if (!was.own) lookAtMenu();
});
function acts(d, yes, act) {
  const a = el('div', 'acts'), no = el('button', '', 'Cancel'), ok = el('button', 'main', yes);
  no.type = ok.type = 'button';
  no.onclick = closeDialog;
  ok.onclick = act;
  a.append(no, ok);
  d.append(a);
  return ok;
}
function ask({title, lead, label, yes, done}) {
  const d = openDialog(title), i = el('input', 'in'), why = el('p', 'why');
  if (lead) d.append(el('p', '', lead));
  i.type = 'text';
  i.placeholder = label;
  i.autocapitalize = 'off';
  i.autocomplete = 'off';
  i.spellcheck = false;
  i.setAttribute('aria-label', label);
  d.append(i, why);
  const go = () => { const s = i.value.trim(); if (s && !ok.disabled) { why.textContent = ''; done(s, ok); } };
  const ok = acts(d, yes, go);
  i.onkeydown = (ev) => { if (ev.key === 'Enter' && !ev.isComposing) { ev.preventDefault(); go(); } };
  i.focus();
}
function askNew() {
  drawer(false);
  const from = byId(view) || table[0];
  if (!from) return;
  ask({
    title: 'New session', label: 'Name', yes: 'Start',
    lead: `The name is also that of its git branch. It starts from what is checked out in ${from.name}.`,
    done(s, ok) { if (send(`CREATE ${from.id} ${s.replace(/\s+/g, '-')}`)) { creating = true; ok.disabled = true; } },
  });
}
document.querySelectorAll('[data-new]').forEach((b) => { b.onclick = askNew; });
function askClose(id) {
  const r = byId(id);
  if (!r) return;
  const d = openDialog('Close session'), name = el('p');
  name.append(el('b', '', r.name));
  d.append(el('p', '', 'All diffs in this worktree will be discarded, and this branch will be deleted:'), name,
    el('p', '', 'Are you sure?'));
  acts(d, 'Yes', () => { send('CLOSE ' + id); closeDialog(); }).previousSibling.focus();
}
function toast(s, bad, act) {
  const t = el('button', 'toast' + (bad ? ' bad' : ''), s), box = $('#toasts');
  t.type = 'button';
  const gone = () => { t.remove(); if (!box.children.length && box.hidePopover && box.matches(':popover-open')) box.hidePopover(); };
  t.onclick = () => { gone(); if (act) act(); };
  while (box.children.length > 2) box.firstChild.remove();
  box.append(t);
  // Above an open dialog: the one that was shown last is on top.
  if (box.showPopover) {
    if (box.matches(':popover-open')) box.hidePopover();
    box.showPopover();
  }
  setTimeout(gone, bad || act ? 6000 : 3200);
}

// The frame -------------------------------------------------------------------------------

function drawer(on) { app.classList.toggle('drawer', on); if (on) lookNow(); }
$('#burger').onclick = () => drawer(true);
$('#sideClose').onclick = $('#veil').onclick = () => drawer(false);
$('#brand').onclick = () => { drawer(false); go(0); };
$('#back').onclick = () => go(0);
$('#size').onclick = () => {
  const at = SIZES.findIndex((s) => s > font);
  font = at < 0 ? SIZES[0] : SIZES[at];
  store.set('avim-font', font);
  measure();
  for (const e of lines.values()) e.remove();
  lines.clear();
  sendSize();
  paint();
  toast('Text size ' + font);
};
addEventListener('keydown', (ev) => { if (ev.key === 'Escape') drawer(false); });

// Above the keyboard of a phone.
const vv = window.visualViewport;
// Where the sheets can be.
function seen() {
  dialog.style.setProperty('--seen', vv.height + 'px');
  dialog.style.setProperty('--seen-top', vv.offsetTop + 'px');
}
function fit() {
  if (vv && Math.abs(vv.scale - 1) < .01) { app.style.height = vv.height + 'px'; seen(); }
  scrollTo(0, 0);
  $('#session').style.setProperty('--dock', $('#dock').offsetHeight + 'px');
  paint();
}
let sizing = 0;
function resized() {
  fit();
  clearTimeout(sizing);
  sizing = setTimeout(() => { sendSize(); if (!view) drawHome(); }, 120);
}
if (vv) { vv.addEventListener('resize', resized); vv.addEventListener('scroll', seen); }
addEventListener('resize', resized);
new ResizeObserver(fit).observe($('#dock'));
addEventListener('hashchange', () => location.reload());

measure();
history.replaceState({id: 0}, '', location.href);
shown(false);
connect();
if (document.fonts && document.fonts.ready) document.fonts.ready.then(() => { measure(); sendSize(); });
})();
