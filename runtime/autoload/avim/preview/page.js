// aVim: the page of ":preview".  See src/avimpreview.c for what the server has.
//
// Maintainer:	Luiz Parente
// Last Change:	2027 Jan 02

'use strict';

(() => {

// Where this is: "/token/v/root/path of the file".
const parts = location.pathname.split('/');
const base = `/${parts[1]}/`;
const root = parts[3];
let quoted, path, name;
const remote = location.search === '?remote=1';
const nonce = document.currentScript.nonce;
const UNSUPPORTED = 'Preview not supported for this file type.';

const body = document.querySelector('main');
const state = document.querySelector('.pv-state');
const note = document.querySelector('.pv-note');
const images = document.querySelector('.pv-images');
const dark = matchMedia('(prefers-color-scheme: dark)');

function setFile(q) {
  quoted = q;
  path = decodeURIComponent(q);
  name = path.replace(/^.*\//, '');
  document.title = name + ' - aVim preview';
  document.querySelector('.pv-bar b').textContent = name;
  document.querySelector('.pv-dir').textContent = path.slice(0, -name.length).replace(/\/$/, '');
}

setFile(parts.slice(4).join('/'));

function tell(text) {
  note.firstElementChild.textContent = text;
  note.hidden = !text;
}

// Addresses in a document {{{1

// A place in the project, as a path of this server, "" when it is not in it.
// "what" is "v" for a page and "f" for an image.
function local(url, what) {
  const top = `${base}${what}/${root}/`;
  // GitHub takes "/" for the top of the project.
  const u = new URL(url[0] === '/' ? top + url.slice(1) : url, location.origin + top + quoted);
  return u.origin === location.origin && u.pathname.startsWith(top) ? u : null;
}

function link(url) {
  url = url.trim();
  if (url[0] === '#') return {href: url};
  try {
    const u = new URL(url, 'preview://local/');
    if (/^(?:https?|mailto|tel):$/.test(u.protocol))
      return {href: u.href, target: '_blank', rel: 'noopener noreferrer'};
    if (u.protocol !== 'preview:') return null;
    if (url.startsWith('//')) return link('https:' + url);
    const to = local(url, 'v');
    return to && {href: to.pathname + to.hash};
  } catch {
    return null;
  }
}

let blocked = 0;

function image(url) {
  url = url.trim();
  try {
    if (/^data:image\//i.test(url)) return url;
    const u = new URL(url, 'preview://local/');
    if (u.protocol === 'preview:' && !url.startsWith('//')) {
      const to = local(url, 'f');
      return to && to.pathname;
    }
    if (!/^(?:https?|preview):$/.test(u.protocol)) return null;
    if (remote) return url.startsWith('//') ? 'https:' + url : u.href;
    blocked++;
  } catch { /* not an address */ }
  return null;
}

const entityBox = document.createElement('textarea');

function entity(s) {
  entityBox.innerHTML = s;
  const t = entityBox.value;
  // "&copyright;" is not one, but a browser takes the start of it.
  return t === s || (t.endsWith(';') && s !== '&semi;') ? null : t;
}

// Elements {{{1

const diagram = text => ({tag: 'figure', attrs: {class: 'pv-diagram'}, kids: [], diagram: text});

function code(text, lang) {
  if (lang.toLowerCase() === 'mermaid') return diagram(text);
  return {tag: 'pre', attrs: {}, kids: [{tag: 'code', attrs: {}, kids: [text], lang, text}]};
}

function treeOf(text) {
  blocked = 0;
  if (/\.(?:mermaid|mmd)$/i.test(name)) return [diagram(text.replace(/^\ufeff/, ''))];
  return Markdown.render(text, {code, link, image, entity});
}

function make(node) {
  if (typeof node === 'string') return document.createTextNode(node);
  const el = document.createElement(node.tag);
  for (const a in node.attrs) el.setAttribute(a, node.attrs[a]);
  if (node.lang) {
    el.code = node;
    if (fill(el)) return el;
  }
  if (node.diagram !== undefined) {
    el.diagram = node.diagram;
    showDiagram(el);
  }
  for (const kid of node.kids) el.append(make(kid));
  return el;
}

function box(tag, cls, text) {
  const el = document.createElement(tag);
  el.className = cls;
  if (text) el.textContent = text;
  return el;
}

// The document {{{1
//
// Only the blocks that changed are replaced.  The others stay as they are, with
// their images and diagrams, and what the reader looks at does not move.

let blocks = [];          // {key, el}

function keep(change) {
  let at = -1;
  if (scrollY > 0) at = blocks.findIndex(b => b.el.getBoundingClientRect && b.el.getBoundingClientRect().bottom > 48);
  // The first one in view, or else the nearest above it, or below it.
  const near = at < 0 ? [] : [blocks[at], ...blocks.slice(0, at).reverse(), ...blocks.slice(at + 1)]
    .filter(b => b.el.getBoundingClientRect);
  const before = near.map(b => b.el.getBoundingClientRect().top);
  change();
  const i = near.findIndex(b => b.el.isConnected);
  if (i >= 0) scrollBy({top: near[i].el.getBoundingClientRect().top - before[i], behavior: 'instant'});
}

function show(tree) {
  const pool = new Map();
  for (const b of blocks) pool.set(b.key, [...(pool.get(b.key) || []), b]);
  const next = tree.map(node => {
    const key = JSON.stringify(node);
    return (pool.get(key) || []).shift() || {key, node};
  });
  keep(() => {
    const open = new Set();
    const old = [];
    for (const b of [...pool.values()].flat().sort((x, y) => blocks.indexOf(x) - blocks.indexOf(y))) {
      if (b.el.querySelectorAll) {
        for (const d of within(b.el, 'details[open]')) open.add(titleOf(d));
        old.push(...within(b.el, '.pv-diagram').filter(d => !drawn.has(keyOf(d)) || drawn.get(keyOf(d)).svg));
      }
      b.el.remove();
    }
    let at = body.firstChild;
    for (const b of next) {
      if (!b.el) {
        b.el = make(b.node);
        delete b.node;
        if (b.el.querySelectorAll) {
          for (const d of within(b.el, 'details')) if (open.has(titleOf(d))) d.open = true;
          // Until it is drawn, and when it has an error, the last one stays.
          for (const d of within(b.el, '.pv-diagram')) {
            const was = old.shift();
            if (was && !(drawn.get(keyOf(d)) || {}).svg) {
              d.last = (drawn.get(keyOf(was)) || {}).svg || was.last;
              showDiagram(d);
            }
          }
        }
      }
      if (b.el === at) at = at.nextSibling;
      else body.insertBefore(b.el, at);
    }
    blocks = next;
  });
  images.hidden = !blocked;
  images.firstElementChild.textContent = blocked === 1 ? 'An image from another site is not loaded.'
    : `${blocked} images from other sites are not loaded.`;
  images.lastElementChild.textContent = blocked === 1 ? 'Load it' : 'Load them';
  color();
  draw();
}

const within = (el, what) => [...(el.matches(what) ? [el] : []), ...el.querySelectorAll(what)];
const titleOf = d => (d.querySelector('summary') || d).textContent.trim();

function message(text) {
  for (const b of blocks) b.el.remove();
  blocks = [{key: '', el: box('p', 'pv-message', text)}];
  body.append(blocks[0].el);
}

// The colors of code {{{1

const painted = new Map();    // the lines of paint.vim, by language and text
const colorKey = node => node.lang + '\n' + node.text;

// Put the colors in "el", when they are known.
function fill(el) {
  const lines = painted.get(colorKey(el.code));
  if (!lines) return false;
  const text = el.code.text.split('\n');
  el.textContent = '';
  let plain = '';
  lines.forEach((line, i) => {
    let at = 0;
    for (const m of line.matchAll(/(\d+)([a-z]?)/g)) {
      const part = text[i].slice(at, at += Number(m[1]));
      if (m[2]) {
        el.append(plain, box('span', 'pv-' + m[2], part));
        plain = '';
      } else plain += part;
    }
    plain += text[i].slice(at) + '\n';
  });
  el.append(plain);
  return true;
}

async function paint(list) {
  const want = new Map();
  let size = 0;
  for (const node of list) {
    const key = colorKey(node);
    if (!/^[\w+#.-]{1,40}$/.test(node.lang) || painted.has(key) || want.has(key)) continue;
    // In bytes it can be three times as much, and the server takes 1 Mbyte.
    if (size + node.text.length > 300000) continue;
    size += node.text.length + 50;
    want.set(key, node);
  }
  if (!want.size) return;
  const count = node => node.text.split('\n').length - 1;
  const nodes = [...want.values()];
  const answer = await fetch(base + 'color', {method: 'POST',
    body: nodes.map(n => `${n.lang}\t${count(n)}\n${n.text}`).join('')});
  if (!answer.ok) return;
  const lines = (await answer.text()).split('\n');
  let at = 0;
  for (const node of nodes) {
    const n = count(node);
    // It stops when it takes too long.
    if (at + n > lines.length - 1) break;
    painted.set(colorKey(node), lines.slice(at, at += n));
  }
}

async function color() {
  const wait = [...body.querySelectorAll('code')].filter(el => el.code && !painted.has(colorKey(el.code)));
  if (!wait.length) return;
  try {
    await paint(wait.map(el => el.code));
  } catch {
    return;
  }
  for (const el of wait) fill(el);
}

// The code in a tree.
function codesOf(nodes, out = []) {
  for (const n of nodes)
    if (typeof n !== 'string') {
      if (n.lang) out.push(n);
      codesOf(n.kids, out);
    }
  return out;
}

// Diagrams {{{1

const drawn = new Map();      // {svg} or {error}
let mermaid = null;
let drawing = false;
let count = 0;

const keyOf = el => (dark.matches ? 'd' : 'l') + el.diagram;

function load() {
  mermaid ??= new Promise((done, failed) => {
    const script = document.createElement('script');
    script.nonce = nonce;
    script.src = base + 'mermaid.js';
    script.onload = () => done(window.mermaid);
    script.onerror = () => {
      mermaid = null;
      script.remove();
      failed(new Error('mermaid.js cannot be loaded.'));
    };
    document.head.append(script);
  });
  return mermaid;
}

function showDiagram(el) {
  const done = drawn.get(keyOf(el));
  el.textContent = '';
  el.classList.toggle('old', !(done && done.svg) && !!el.last);
  if (done && done.error) {
    el.append(box('div', 'pv-error', done.error));
    if (!el.last) {
      const pre = document.createElement('pre');
      pre.append(box('code', '', el.diagram));
      el.append(pre);
    }
  }
  const svg = (done && done.svg) || el.last;
  if (svg) {
    const inner = box('div', 'pv-svg');
    inner.innerHTML = svg;
    for (const a of inner.querySelectorAll('a')) {
      a.setAttribute('target', '_blank');
      a.setAttribute('rel', 'noopener noreferrer');
    }
    el.append(inner);
  } else if (!done) el.append(box('div', 'pv-wait', 'Drawing\u2026'));
}

// One after the other, from the top.  The document can change meanwhile.
async function draw() {
  if (drawing) return;
  drawing = true;
  for (;;) {
    const el = [...body.querySelectorAll('.pv-diagram')].find(d => !drawn.has(keyOf(d)));
    if (!el) break;
    const key = keyOf(el);
    const id = 'pv-svg-' + ++count;
    let result;
    try {
      const m = await load();
      // As on GitHub.  A document can choose something else.
      m.initialize({startOnLoad: false, securityLevel: 'strict', suppressErrorRendering: true,
        theme: key[0] === 'd' ? 'dark' : 'default', look: 'classic', layout: 'dagre'});
      result = {svg: (await m.render(id, el.diagram)).svg};
    } catch (e) {
      result = {error: String((e && e.message) || e)};
    }
    for (const left of document.querySelectorAll(`body > #${id}, body > #d${id}`)) left.remove();
    drawn.set(key, result);
    keep(() => {
      for (const d of body.querySelectorAll('.pv-diagram')) if (keyOf(d) === key) showDiagram(d);
    });
  }
  drawing = false;
}

dark.addEventListener('change', () => {
  keep(() => {
    for (const d of body.querySelectorAll('.pv-diagram')) showDiagram(d);
  });
  draw();
});

// The place in the document {{{1

const PLACE = 'place:' + location.pathname;
history.scrollRestoration = 'manual';

addEventListener('pagehide', () => {
  const at = blocks.findIndex(b => b.el.getBoundingClientRect && b.el.getBoundingClientRect().bottom > 48);
  if (at >= 0) sessionStorage.setItem(PLACE, JSON.stringify([at, scrollY ? blocks[at].el.getBoundingClientRect().top : null]));
});

// After it was loaded for the first time: where the address says, or where it
// was before a reload.
const [lastAt, lastTop] = JSON.parse(sessionStorage.getItem(PLACE) || '[-1, null]');

function goToPlace() {
  let id = location.hash.slice(1);
  try {
    id = decodeURIComponent(id);
  } catch { /* it is used as it is */ }
  const to = id && (document.getElementById(id) || document.getElementById(id.toLowerCase())
    || document.getElementsByName(id)[0]);
  if (to) {
    to.scrollIntoView();
    return;
  }
  if (lastTop !== null && blocks[lastAt] && blocks[lastAt].el.getBoundingClientRect)
    scrollBy({top: blocks[lastAt].el.getBoundingClientRect().top - lastTop, behavior: 'instant'});
}

// An image above it that comes later moves it away, until the reader does.
let settling = true;
for (const what of ['wheel', 'touchstart', 'pointerdown', 'keydown'])
  addEventListener(what, () => { settling = false; }, {passive: true, once: true});
body.addEventListener('load', () => { if (settling && shown) goToPlace(); }, true);

// The server {{{1

let have = null;              // what the file was like that is shown
let want = null;
let loading = false;
let shown = false;

async function get() {
  if (loading) return;
  loading = true;
  try {
    do {
      want = null;
      let answer, text;
      try {
        answer = await fetch(`${base}d/${root}/${quoted}`);
        text = await answer.text();
      } catch {
        // The server is gone, listen() tells.
        return;
      }
      const file = answer.headers.get('X-File');
      if (answer.ok) {
        const tree = treeOf(text);
        // The colors are mostly there in time, then the code does not flash.
        if (shown) await Promise.race([paint(codesOf(tree)).catch(() => {}),
          new Promise(done => setTimeout(done, 300))]);
        show(tree);
        tell('');
        if (!shown) goToPlace();
        shown = true;
      } else if (answer.status === 413) message('This file is too large for a preview.');
      else if (!shown) message(answer.status === 415 ? UNSUPPORTED : 'This file does not exist.');
      have = file;
      if (!answer.ok) break;
    } while (want !== null && want !== have);
  } finally {
    loading = false;
  }
}

// An HTML file {{{1
//
// It is shown as it is, in a frame.  It comes from another port, so that its
// scripts cannot reach this page.  There live.js is put in it, which says what
// is shown and does what it is asked here.

const frame = document.querySelector('.pv-site');
const HTML = /\.html?$/i;
let site = null;              // {origin, top, tab}: where the files of it are
let answered = false;         // the page in the frame can be asked something
let gone = false;
let asked = 0;
let changing = 0;
const changes = new Set();

async function openSite() {
  const answer = await fetch(`${base}s/${root}/${quoted}`);
  if (!answer.ok) {
    message('This file cannot be shown.');
    return;
  }
  const [port, tab, there] = (await answer.text()).split(' ');
  const origin = `http://${location.hostname}:${port}`;
  site = {origin, top: `/${tab}/`, tab, port};
  if (there === '1') loadFrame();
  else {
    gone = true;
    message('This file does not exist.');
  }
}

function loadFrame() {
  for (const b of blocks) b.el.remove();
  blocks = [];
  body.hidden = true;
  frame.hidden = false;
  document.body.classList.add('pv-with-site');
  frame.src = site.origin + site.top + quoted + location.hash;
  wait(() => tell(`The page does not come. When aVim runs on another computer, port ${site.port} has to be forwarded too.`));
}

// Call "late" when nothing comes from the frame.
function wait(late) {
  clearTimeout(asked);
  asked = setTimeout(late, 4000);
}

// A file changed that the page uses, "" when nothing did.
function siteEvent(word, file) {
  const mine = file === '' || file === path;
  if (mine && word === 'gone') {
    gone = true;
    if (answered) tell('This file is gone. This is what was in it.');
    return;
  }
  if (mine && gone) {
    gone = false;
    tell('');
  } else if (file === '') return;
  changes.add(file);
  // There can be more of them, when an agent writes them or a program does.
  clearTimeout(changing);
  changing = setTimeout(update, 100);
}

function update() {
  if (gone) return;
  const files = [...changes];
  changes.clear();
  if (!answered) {
    loadFrame();
    return;
  }
  const css = files.every(f => /\.css$/i.test(f)) ? files : null;
  frame.contentWindow.postMessage({avim: css ? 'css' : 'reload', css}, site.origin);
  wait(loadFrame);
}

addEventListener('message', e => {
  if (!site || e.source !== frame.contentWindow || e.origin !== site.origin || !e.data) return;
  const at = e.data.avim;
  if (typeof at !== 'string') return;
  clearTimeout(asked);
  if (!answered) tell('');
  answered = true;
  if (!at.startsWith(site.top)) return;
  // The reader can follow a link there, then that file is the one to show.
  const to = at.slice(site.top.length).replace(/(^|\/)$/, '$1index.html');
  try {
    if (decodeURIComponent(to) === path) return;
  } catch {
    return;
  }
  const url = `${base}v/${root}/${to}`;
  if (!HTML.test(to)) {
    location.replace(url);
    return;
  }
  history.replaceState(null, '', url);
  setFile(to);
  gone = false;
  const old = events;
  listen();
  if (old) old.close();
});

frame.addEventListener('load', () => {
  // The keys are for the page.
  if (document.activeElement === document.body) frame.focus();
});

// Events {{{1

let failed = 0;
let events = null;

function listen() {
  events = new EventSource(`${base}e/${root}/${quoted}${site ? '?tab=' + site.tab : ''}`);
  events.onmessage = e => {
    const at = e.data.indexOf(' ');
    const word = e.data.slice(0, at), arg = e.data.slice(at + 1);
    if (word === 'go') {
      location.href = arg;
      return;
    }
    if (word === 'end') {
      ended();
      return;
    }
    if (failed) tell('');
    failed = 0;
    state.textContent = 'Live';
    state.classList.add('on');
    if (site) siteEvent(word, arg);
    else if (word === 'gone') {
      if (shown) tell('This file is gone. This is what was in it.');
      have = '';
    } else if (arg !== have) {
      want = arg;
      get();
    }
  };
  events.onerror = ended;
}

// It also comes here when the computer was asleep: try again for a while.
function ended() {
  if (!events) return;
  events.close();
  events = null;
  if (++failed === 3) {
    state.textContent = 'Ended';
    state.classList.remove('on');
    tell('The preview has ended. Press Space p in aVim to open it again.');
  }
  if (failed < 60) setTimeout(listen, failed < 4 ? 500 : 5000);
}

(HTML.test(name) ? openSite() : get()).then(listen);

})();

// vim: sw=2 ts=8 et fdm=marker
