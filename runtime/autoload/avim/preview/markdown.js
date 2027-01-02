// aVim: Markdown for the preview, see src/avimpreview.c.
//
// Maintainer:	Luiz Parente
// Last Change:	2027 Jan 02
//
// This is CommonMark with what GitHub adds to it: tables, task lists,
// strikethrough, links without brackets, footnotes, alerts, emoji by name and
// links to headings.
//
// Nothing here knows about the page.  render() makes a tree, of strings and of
// {tag, attrs, kids}, and page.js makes elements of that.  HTML in a document
// is not passed on: it is read here, and only tags and attributes that are
// harmless come out.

'use strict';

const Markdown = (() => {

// Blocks {{{1
//
// A document is read line by line.  Each line first continues the blocks that
// are open, then starts new ones, and what is left is text.  Text is looked at
// when everything is read, because a link can be defined below its use.

const FENCE = /^(?:`{3,}(?!.*`)|~{3,})/;
const HR = /^(?:\*[ \t]*){3,}$|^(?:_[ \t]*){3,}$|^(?:-[ \t]*){3,}$/;
const ATX = /^#{1,6}(?:[ \t]+|$)/;
const ITEM = /^(?:([*+-])|(\d{1,9})([.)]))(?=[ \t]|$)/;
const FOOTNOTE = /^\[\^([^\]\s\[]+)\]:[ \t]*/;
const DELIMITER = /^\|?[ \t]*:?-+:?[ \t]*(?:\|[ \t]*:?-+:?[ \t]*)*\|?[ \t]*$/;
const ALERT = /^\[!(note|tip|important|warning|caution)\][ \t]*(?:\n|$)/i;

const NAME = '[A-Za-z][A-Za-z0-9-]*';
const ATTR = '(?:\\s+[a-zA-Z_:][a-zA-Z0-9:._-]*(?:\\s*=\\s*(?:[^"\'=<>`\\x00-\\x20]+|\'[^\']*\'|"[^"]*"))?)';
const TAG = `<${NAME}${ATTR}*\\s*/?>|</${NAME}\\s*>`;
const HTML = new RegExp(`(?:${TAG}|<!-->|<!--->|<!--[\\s\\S]*?-->|<[?][\\s\\S]*?[?]>|<![A-Za-z][^>]*>|<!\\[CDATA\\[[\\s\\S]*?\\]\\]>)`, 'y');
const BLOCK_TAGS = 'address|article|aside|base|basefont|blockquote|body|caption|center|col|colgroup|dd|details|dialog|dir|div|dl|dt|fieldset|figcaption|figure|footer|form|frame|frameset|h[1-6]|head|header|hr|html|iframe|legend|li|link|main|menu|menuitem|nav|noframes|ol|optgroup|option|p|param|search|section|summary|table|tbody|td|tfoot|th|thead|title|tr|track|ul';
// How HTML that is a block starts and ends.  No end: a blank line.
const HTML_BLOCKS = [
  [/^<(?:script|pre|textarea|style)(?:\s|>|$)/i, /<\/(?:script|pre|textarea|style)>/i],
  [/^<!--/, /-->/],
  [/^<[?]/, /[?]>/],
  [/^<![A-Za-z]/, />/],
  [/^<!\[CDATA\[/, /\]\]>/],
  [new RegExp(`^</?(?:${BLOCK_TAGS})(?:\\s|/?>|$)`, 'i'), null],
  [new RegExp(`^(?:${TAG})\\s*$`, 'i'), null],
];

// More blocks or marks in each other than this are text: nobody reads them, and
// they would take all memory.
const DEEP = 100;

// Without the characters "chars" at the end.  A regexp takes very long for this
// when there are many of them in the middle.
function cut(s, chars) {
  let end = s.length;
  while (end && chars.includes(s[end - 1])) end--;
  return s.slice(0, end);
}

const blankLine = s => !/[^ \t]/.test(s);

class Blocks {
  constructor(text) {
    this.doc = {type: 'doc', kids: [], parent: null};
    this.tip = this.doc;
    this.refs = new Map();
    this.notes = new Map();
    const lines = text.replace(/\0/g, '\ufffd').split(/\r\n|\n|\r/);
    if (lines[lines.length - 1] === '') lines.pop();
    let from = this.frontMatter(lines);
    for (; from < lines.length; from++) this.line(lines[from]);
    while (this.tip) this.close(this.tip);
  }

  // The settings at the top of a file, between two lines of dashes.
  frontMatter(lines) {
    if (lines[0] !== '---' || !/^[\w"'-]+[ \t]*:/.test(lines[1] || '')) return 0;
    const end = lines.findIndex((l, i) => i > 0 && /^(?:---|\.\.\.)[ \t]*$/.test(l));
    if (end < 0) return 0;
    this.doc.kids.push({type: 'code', kids: [], parent: this.doc, info: 'yaml',
      text: lines.slice(1, end).join('\n') + '\n'});
    return end + 1;
  }

  add(type, more) {
    while (!this.holds(this.tip, type)) this.close(this.tip);
    const node = {type, kids: [], parent: this.tip, open: true, text: '', deep: (this.tip.deep || 0) + 1, ...more};
    this.tip.kids.push(node);
    this.tip = node;
    return node;
  }

  holds(parent, type) {
    switch (parent.type) {
      case 'doc': case 'quote': case 'item': case 'note': return type !== 'item';
      case 'list': return type === 'item';
    }
    return false;
  }

  close(node) {
    node.open = false;
    this.tip = node.parent;
    if (node.type === 'para') {
      this.takeRefs(node);
      if (!/[^ \t\n]/.test(node.text)) node.parent.kids.splice(node.parent.kids.indexOf(node), 1);
    } else if (node.type === 'code' && !node.fence) {
      node.text = node.text.replace(/\n(?:[ \t]*\n)+$/, '\n');
    } else if (node.type === 'list') {
      // It is loose when there is a blank line between two things in it.
      node.tight = !node.kids.some((item, i) =>
        (item.blankEnd && i < node.kids.length - 1)
        || item.kids.some((kid, k) => this.endsBlank(kid)
            && (k < item.kids.length - 1 || i < node.kids.length - 1)));
    }
  }

  endsBlank(node) {
    while (node) {
      if (node.blankEnd) return true;
      if (node.type !== 'list' && node.type !== 'item') return false;
      node = node.kids[node.kids.length - 1];
    }
    return false;
  }

  // Where the line is read: "at" is a character, "col" a column.  A tab can be
  // used in part, then "rest" columns of it are left.
  move(n, columns) {
    const s = this.s;
    while (n > 0 && this.at < s.length) {
      if (s[this.at] === '\t') {
        const wide = this.rest || 4 - this.col % 4;
        if (columns) {
          const take = Math.min(wide, n);
          this.col += take;
          n -= take;
          this.rest = wide - take;
          if (!this.rest) this.at++;
        } else {
          this.rest = 0;
          this.col += wide;
          this.at++;
          n--;
        }
      } else {
        this.at++;
        this.col++;
        n--;
      }
    }
  }

  look() {
    let i = this.at, col = this.col;
    for (; i < this.s.length; i++) {
      if (this.s[i] === ' ') col++;
      else if (this.s[i] === '\t') col += i === this.at && this.rest ? this.rest : 4 - col % 4;
      else break;
    }
    this.next = i;
    this.indent = col - this.col;
    this.blank = i >= this.s.length;
  }

  skip() {
    this.move(this.next - this.at);
    this.look();
  }

  left() {
    return (this.rest ? ' '.repeat(this.rest) + this.s.slice(this.at + 1) : this.s.slice(this.at));
  }

  line(s) {
    this.s = s;
    this.at = this.col = this.rest = 0;
    let box = this.doc;
    for (;;) {
      const last = box.kids[box.kids.length - 1];
      if (!last || !last.open) break;
      this.look();
      const ok = this.goesOn(last);
      if (ok === 2) return;
      if (!ok) break;
      box = last;
    }
    this.look();
    const old = this.tip;
    // Blocks that do not go on are closed, but not yet: the line can still be
    // more text of the paragraph in them.
    const finish = () => { while (this.tip !== box) this.close(this.tip); };
    let leaf = box.type === 'code' || box.type === 'html';
    while (!leaf) {
      this.look();
      const kind = this.start(box, finish);
      if (!kind) break;
      box = this.tip;
      leaf = kind === 2;
      if (kind === 3) return;
    }
    this.look();
    if (!leaf && old === this.tip && old !== box && !this.blank && old.type === 'para') {
      old.text += this.s.slice(this.next) + '\n';
      return;
    }
    finish();
    if (this.blank && box.kids.length) box.kids[box.kids.length - 1].blankEnd = true;
    // A blank line after the mark of an item does not make a list loose.
    const empty = this.blank && !(box.type === 'quote' || (box.type === 'code' && box.fence)
      || (box.type === 'item' && !box.kids.length && box.fresh));
    for (let b = box; b; b = b.parent) b.blankEnd = b === box ? empty : false;
    box.fresh = false;
    switch (box.type) {
      case 'code':
        box.text += this.left() + '\n';
        return;
      case 'html':
        box.text += this.left() + '\n';
        if (box.end && box.end.test(this.s.slice(this.at))) this.close(box);
        return;
      case 'table':
        box.rows.push(this.cells(this.s.slice(this.next), box.align.length));
        return;
      case 'para':
        box.text += this.s.slice(this.next) + '\n';
        return;
    }
    if (!this.blank) this.add('para').text = this.s.slice(this.next) + '\n';
  }

  // Whether the line goes on with "node": 0 no, 1 yes, 2 yes and it is done.
  goesOn(node) {
    switch (node.type) {
      case 'list':
        return 1;
      case 'quote':
        if (this.indent > 3 || this.s[this.next] !== '>') return 0;
        this.skip();
        this.move(1);
        if (/[ \t]/.test(this.s[this.at] || '')) this.move(1, true);
        return 1;
      case 'item':
        if (this.blank) {
          if (!node.kids.length) return 0;
          this.skip();
          return 1;
        }
        if (this.indent < node.width) return 0;
        this.move(node.width, true);
        return 1;
      case 'note':
        if (this.blank) this.skip();
        else if (this.indent >= 4) this.move(4, true);
        else return 0;
        return 1;
      case 'code':
        if (node.fence) {
          const m = this.indent < 4 && /^(`{3,}|~{3,})[ \t]*$/.exec(this.s.slice(this.next));
          if (m && m[1][0] === node.fence[0] && m[1].length >= node.fence.length) {
            while (this.tip !== node) this.close(this.tip);
            this.close(node);
            return 2;
          }
          for (let i = node.indent; i > 0 && /[ \t]/.test(this.s[this.at] || ''); i--) this.move(1, true);
          return 1;
        }
        if (this.indent >= 4) this.move(4, true);
        else if (this.blank) this.skip();
        else return 0;
        return 1;
      case 'html':
        return this.blank && !node.end ? 0 : 1;
      case 'para': case 'table':
        return this.blank ? 0 : 1;
    }
    return 0;
  }

  // Try to start a block: 0 no, 1 one with blocks in it, 2 one with text, 3
  // the line is done.
  start(box, finish) {
    const s = this.s.slice(this.next);
    let m;
    if (this.indent > 3) {
      if (this.blank || this.tip.type === 'para') return 0;
      finish();
      this.move(4, true);
      this.add('code');
      return 2;
    }
    if (this.blank) return 0;
    const room = (box.deep || 0) < DEEP;
    if (s[0] === '>' && room) {
      finish();
      this.skip();
      this.move(1);
      if (/[ \t]/.test(this.s[this.at] || '')) this.move(1, true);
      this.add('quote');
      return 1;
    }
    if ((m = ATX.exec(s))) {
      finish();
      let text = cut(s.slice(m[0].length), ' \t');
      // It can be closed with more of them, after a space.
      const open = cut(text, '#');
      if (!open || /[ \t]$/.test(open)) text = open;
      const node = this.add('heading', {level: m[0].trim().length, text});
      this.close(node);
      return 3;
    }
    if ((m = FENCE.exec(s))) {
      finish();
      this.add('code', {fence: m[0], indent: this.indent, info: s.slice(m[0].length).trim()});
      return 3;
    }
    if (s[0] === '<')
      for (let i = 0; i < HTML_BLOCKS.length; i++) {
        const [begin, end] = HTML_BLOCKS[i];
        if (begin.test(s) && (i < 6 || (box.type !== 'para' && this.tip.type !== 'para'))) {
          finish();
          this.add('html', {end});
          return 2;
        }
      }
    if (box.type === 'para' && (m = /^(?:(=+)|-+)[ \t]*$/.exec(s))) {
      // Only links can be defined there, then it is not a heading.
      this.takeRefs(box);
      if (/[^ \t\n]/.test(box.text)) {
        finish();
        box.type = 'heading';
        box.level = m[1] ? 1 : 2;
        this.close(box);
        return 3;
      }
    }
    if (box.type === 'para' && DELIMITER.test(s) && this.table(box, s, finish)) return 3;
    if (HR.test(s)) {
      finish();
      this.close(this.add('hr'));
      return 3;
    }
    if (room && (m = FOOTNOTE.exec(s))) {
      finish();
      this.skip();
      this.move(m[0].length);
      const node = this.add('note', {label: m[1]});
      const key = label(m[1]);
      if (!this.notes.has(key)) this.notes.set(key, node);
      return 1;
    }
    if (room && (m = ITEM.exec(s))) {
      const para = box.type === 'para';
      const rest = s.slice(m[0].length);
      // In a paragraph only a list that looks like one starts.
      if (para && (blankLine(rest) || (m[2] && Number(m[2]) !== 1))) return 0;
      finish();
      const indent = this.indent;
      this.skip();
      this.move(m[0].length);
      this.look();
      let pad = this.indent;
      if (this.blank || pad > 4) pad = 1;
      if (!this.blank) this.move(pad, true);
      else this.skip();
      const kind = m[1] || m[3];
      while (this.tip.type !== 'list' && !this.holds(this.tip, 'list')) this.close(this.tip);
      if (this.tip.type !== 'list' || this.tip.kind !== kind) {
        if (this.tip.type === 'list') this.close(this.tip);
        this.add('list', {kind, ordered: !!m[2], first: m[2] ? Number(m[2]) : 0});
      }
      this.add('item', {width: indent + m[0].length + pad, fresh: true});
      return 1;
    }
    return 0;
  }

  // "box" ends with the header of a table when it has as many cells as "s".
  table(box, s, finish) {
    const lines = box.text.replace(/\n$/, '').split('\n');
    const align = this.cells(s).map(c =>
      /^:.*:$/.test(c) ? 'center' : c[0] === ':' ? 'left' : /:$/.test(c) ? 'right' : '');
    const head = this.cells(lines.pop());
    if (head.length !== align.length) return false;
    finish();
    // What is above it stays a paragraph.
    box.text = lines.length ? lines.join('\n') + '\n' : '';
    this.close(box);
    this.add('table', {align, rows: [head]});
    return true;
  }

  cells(s, count) {
    const out = [];
    let cell = '';
    s = s.trim();
    let i = s[0] === '|' ? 1 : 0;
    for (; i < s.length; i++) {
      if (s[i] === '\\' && s[i + 1] === '|') {
        cell += '|';
        i++;
      } else if (s[i] === '\\' && i + 1 < s.length) {
        cell += s[i] + s[++i];
      } else if (s[i] === '|') {
        out.push(cell.trim());
        cell = '';
        if (i === s.length - 1) cell = null;
      } else {
        cell += s[i];
      }
    }
    if (cell !== null) out.push(cell.trim());
    if (count !== undefined) {
      while (out.length < count) out.push('');
      out.length = count;
    }
    return out;
  }

  // Take the definitions of links from the start of a paragraph.
  takeRefs(node) {
    while (node.text[0] === '[') {
      const n = this.takeRef(node.text);
      if (!n) break;
      node.text = node.text.slice(n);
    }
  }

  takeRef(s) {
    const m = /^\[((?:[^\\\[\]]|\\[\s\S]){1,999})\]:/.exec(s);
    if (!m || !m[1].trim()) return 0;
    let at = m[0].length + space(s, m[0].length);
    const url = destination(s, at);
    if (!url || url.end === at) return 0;
    at = url.end;
    let title = null, end = at;
    const gap = space(s, at);
    if (gap) {
      const t = linkTitle(s, at + gap);
      if (t) {
        const rest = /^[ \t]*(?:\n|$)/.exec(s.slice(t.end));
        if (rest) {
          title = t.text;
          end = t.end + rest[0].length;
        }
      }
    }
    if (title === null) {
      const rest = /^[ \t]*(?:\n|$)/.exec(s.slice(at));
      if (!rest) return 0;
      end = at + rest[0].length;
    }
    const key = label(m[1]);
    if (!this.refs.has(key)) this.refs.set(key, {url: url.text, title});
    return end;
  }
}

// The name of a link, in the form that is compared.
const label = s => s.trim().replace(/[ \t\r\n]+/g, ' ').toLowerCase().toUpperCase();

// How much space there is at "at", with at most one line break.
const space = (s, at) => /^[ \t]*(?:\n[ \t]*)?/.exec(s.slice(at, at + 2000))[0].length;

// Text {{{1

const PUNCTUATION = /[\p{P}\p{S}]/u;
const ESCAPABLE = /[!-/:-@[-`{-~]/;
const ENTITY = /&(?:#[xX][0-9a-fA-F]{1,6}|#[0-9]{1,7}|[A-Za-z][A-Za-z0-9]{1,31});/y;

let entity = () => null;

function decode(s) {
  if (s[1] !== '#') return entity(s);
  const code = /[xX]/.test(s[2]) ? parseInt(s.slice(3), 16) : parseInt(s.slice(2), 10);
  return code === 0 || code > 0x10ffff || (code >= 0xd800 && code < 0xe000)
    ? '\ufffd' : String.fromCodePoint(code);
}

// Without the backslashes and the entities.
function plain(s) {
  if (!/[\\&]/.test(s)) return s;
  return s.replace(/\\([!-/:-@[-`{-~])|&(?:#[xX][0-9a-fA-F]{1,6}|#[0-9]{1,7}|[A-Za-z][A-Za-z0-9]{1,31});/g,
    (all, c) => c || decode(all) || all);
}

function destination(s, at) {
  if (s[at] === '<') {
    const m = /<((?:[^<>\n\\]|\\.)*)>/y;
    m.lastIndex = at;
    const r = m.exec(s);
    return r && {text: plain(r[1]), end: m.lastIndex};
  }
  let i = at, deep = 0;
  for (; i < s.length; i++) {
    const c = s[i];
    if (c === '\\' && ESCAPABLE.test(s[i + 1] || '')) i++;
    else if (c === '(') {
      if (++deep > 32) return null;
    } else if (c === ')') {
      if (!deep) break;
      deep--;
    } else if (c <= ' ' || c === '\x7f') break;
  }
  return deep ? null : {text: plain(s.slice(at, i)), end: i};
}

function linkTitle(s, at) {
  const close = {'"': '"', '\'': '\'', '(': ')'}[s[at]];
  if (!close) return null;
  for (let i = at + 1; i < s.length; i++) {
    if (s[i] === '\\') i++;
    else if (s[i] === close) return {text: plain(s.slice(at + 1, i)), end: i + 1};
    else if (s[at] === '(' && s[i] === '(') return null;
  }
  return null;
}

// Makes the nodes of the text "s".
class Inlines {
  constructor(s, blocks) {
    this.s = s;
    this.blocks = blocks;
    this.at = 0;
    this.out = [];
    this.marks = [];      // runs of "*", "_" and "~"
    this.brackets = [];
    this.ticks = null;
    this.endless = {};
  }

  parse() {
    while (this.at < this.s.length) this.step();
    this.pair(0);
    return this.out;
  }

  text(t) {
    const last = this.out[this.out.length - 1];
    if (last && last.type === 'text' && !last.mark) last.text += t;
    else this.out.push({type: 'text', text: t});
  }

  step() {
    const s = this.s, c = s[this.at];
    switch (c) {
      case '\n': return this.newline();
      case '\\': {
        const next = s[this.at + 1];
        if (next === '\n') {
          this.out.push({type: 'br'});
          this.at += 2;
          this.at += /^[ \t]*/.exec(s.slice(this.at))[0].length;
        } else if (next && ESCAPABLE.test(next)) {
          // Not text that is looked at for links and emoji.
          this.out.push({type: 'text', text: next, mark: true});
          this.at += 2;
        } else {
          this.text('\\');
          this.at++;
        }
        return;
      }
      case '`': return this.code();
      case '*': case '_': case '~': return this.mark(c);
      case '[':
        if (s[this.at + 1] === '^' && this.note()) return;
        this.brackets.push({pos: this.push('['), at: this.at, marks: this.marks.length, active: true});
        this.at++;
        return;
      case '!':
        if (s[this.at + 1] === '[' && !(s[this.at + 2] === '^' && this.noteAt(this.at + 1))) {
          this.brackets.push({pos: this.push('!['), at: this.at + 1, marks: this.marks.length,
            active: true, image: true});
          this.at += 2;
        } else {
          this.text('!');
          this.at++;
        }
        return;
      case ']': return this.bracket();
      case '<': return this.angle();
      case '&': {
        ENTITY.lastIndex = this.at;
        const m = ENTITY.exec(s);
        const t = m && decode(m[0]);
        if (t) this.out.push({type: 'text', text: t, mark: true});
        else this.text('&');
        this.at += t ? m[0].length : 1;
        return;
      }
    }
    this.words();
  }

  push(t) {
    this.out.push({type: 'text', text: t, mark: true});
    return this.out.length - 1;
  }

  // Text without special characters, up to the next one or to an address.
  words() {
    const plainText = /[^\n\\`*_~[\]!<&]+/y;
    plainText.lastIndex = this.at;
    const run = plainText.exec(this.s)[0];
    const address = /(?:https?|ftp):\/\/|www\./gi;
    let m;
    while ((m = address.exec(run))) {
      const at = this.at + m.index;
      const before = at ? this.s[at - 1] : ' ';
      if (/^www/i.test(m[0]) ? !/[\s*_~(\[]/.test(before) : /[\p{L}\p{N}]/u.test(before)) continue;
      const url = this.address(at);
      if (!url) continue;
      if (m.index) this.text(run.slice(0, m.index));
      this.out.push({type: 'link', url: (/^www/i.test(url) ? 'http://' : '') + url, title: null,
        auto: true, kids: [{type: 'text', text: url, mark: true}]});
      this.at = at + url.length;
      return;
    }
    this.text(run);
    this.at += run.length;
  }

  // The address at "at", without what belongs to the sentence around it.
  address(at) {
    const all = /[^\s<]*/y;
    all.lastIndex = at;
    let url = all.exec(this.s)[0];
    // In the text of a link it ends with that.
    if (this.brackets.length && url.includes(']')) url = url.slice(0, url.indexOf(']'));
    let open = 0, shut = 0;
    for (const c of url) {
      if (c === '(') open++;
      else if (c === ')') shut++;
    }
    for (;;) {
      const entityEnd = /&[A-Za-z0-9]+;$/.exec(url);
      if (entityEnd) url = url.slice(0, entityEnd.index);
      else if (/[?!.,:*_~'";]$/.test(url)) url = url.slice(0, -1);
      else if (/\)$/.test(url) && shut > open) {
        url = url.slice(0, -1);
        shut--;
      } else break;
    }
    const host = /^(?:[a-z]+:\/\/)?([^/?#]*)/i.exec(url)[1].replace(/^[^@]*@|:\d*$/g, '');
    const parts = host.split('.');
    if (!/^[^\p{P}\s]/u.test(host) || parts.slice(-2).some(p => p.includes('_'))) return null;
    return /^www\./i.test(url) && parts.length < 2 ? null : url;
  }

  newline() {
    this.at++;
    const last = this.out[this.out.length - 1];
    let hard = false;
    if (last && last.type === 'text') {
      hard = last.text.endsWith('  ');
      last.text = cut(last.text, ' \t');
    }
    this.out.push({type: hard ? 'br' : 'soft'});
    this.at += /^[ \t]*/.exec(this.s.slice(this.at, this.at + 1000))[0].length;
  }

  code() {
    const s = this.s;
    const n = /`+/y;
    n.lastIndex = this.at;
    const open = n.exec(s)[0];
    const from = n.lastIndex;
    if (!this.ticks) {
      // Where each length of a run is, so that none is looked for twice.
      this.ticks = new Map();
      for (const m of s.matchAll(/`+/g)) {
        if (!this.ticks.has(m[0].length)) this.ticks.set(m[0].length, []);
        this.ticks.get(m[0].length).push(m.index);
      }
    }
    const list = this.ticks.get(open.length) || [];
    while (list.length && list[0] < from) list.shift();
    if (!list.length) {
      this.text(open);
      this.at = from;
      return;
    }
    let text = s.slice(from, list[0]).replace(/\n/g, ' ');
    if (/^ .* $/.test(text) && /[^ ]/.test(text)) text = text.slice(1, -1);
    this.out.push({type: 'code', text});
    this.at = list[0] + open.length;
  }

  angle() {
    const s = this.s;
    let m = /<([A-Za-z][A-Za-z0-9.+-]{1,31}:[^\s<>]*)>/y;
    m.lastIndex = this.at;
    let r = m.exec(s);
    let url = r && r[1];
    if (!r) {
      m = /<([a-zA-Z0-9.!#$%&'*+/=?^_`{|}~-]+@[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?(?:\.[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?)*)>/y;
      m.lastIndex = this.at;
      r = m.exec(s);
      url = r && 'mailto:' + r[1];
    }
    if (r) {
      this.out.push({type: 'link', url, title: null, auto: true,
        kids: [{type: 'text', text: r[1], mark: true}]});
      this.at = m.lastIndex;
      return;
    }
    HTML.lastIndex = this.at;
    r = this.ends(s) && HTML.exec(s);
    if (r) {
      this.out.push({type: 'html', text: r[0]});
      this.at = HTML.lastIndex;
      return;
    }
    this.text('<');
    this.at++;
  }

  // Whether what starts at "<" can have an end, for what can be long.
  ends(s) {
    for (const [begin, end] of [['<!--', '-->'], ['<?', '?>'], ['<![CDATA[', ']]>'], ['<!', '>']])
      if (s.startsWith(begin, this.at)) {
        if (this.endless[end] === undefined) this.endless[end] = s.lastIndexOf(end);
        return this.endless[end] > this.at;
      }
    return true;
  }

  // The label of the footnote that is used at "at", or nothing.
  noteAt(at) {
    const m = /\[\^([^\]\s\[]+)\]/y;
    m.lastIndex = at;
    const r = m.exec(this.s);
    return r && this.blocks.notes.has(label(r[1])) ? r[1] : '';
  }

  note() {
    const name = this.noteAt(this.at);
    if (!name) return false;
    this.out.push({type: 'ref', label: label(name)});
    this.at += name.length + 3;
    return true;
  }

  mark(c) {
    const s = this.s;
    let end = this.at;
    while (s[end] === c) end++;
    const n = end - this.at;
    const before = this.at ? prevChar(s, this.at) : '\n';
    const after = end < s.length ? String.fromCodePoint(s.codePointAt(end)) : '\n';
    const spaceAfter = /\s/.test(after), spaceBefore = /\s/.test(before);
    const punctAfter = PUNCTUATION.test(after), punctBefore = PUNCTUATION.test(before);
    const left = !spaceAfter && (!punctAfter || spaceBefore || punctBefore);
    const right = !spaceBefore && (!punctBefore || spaceAfter || punctAfter);
    const pos = this.push(s.slice(this.at, end));
    this.at = end;
    if (c === '~' && n > 2) return;
    this.marks.push({c, n, all: n, pos,
      open: c === '_' ? left && (!right || punctBefore) : left,
      shut: c === '_' ? right && (!left || punctAfter) : right});
  }

  // Make emphasis of the runs from "from" on.
  pair(from) {
    const marks = this.marks;
    // Below these there is nothing for a run of that kind.
    const bottom = new Map();
    let i = from, seen = -1;
    let full = -1;        // where the marks are that have DEEP others in them
    let gone = 0;         // how many nodes before marks[i] were put in others
    while (i < marks.length) {
      const shut = marks[i];
      if (shut && seen !== i) shut.pos -= gone;
      seen = i;
      if (!shut || !shut.shut || !shut.n) {
        i++;
        continue;
      }
      const kind = shut.c + (shut.c === '~' ? shut.n : (shut.open ? 3 : 0) + shut.all % 3);
      const stop = bottom.has(kind) ? bottom.get(kind) : from;
      let k = i - 1;
      for (; k >= stop; k--) {
        const open = marks[k];
        if (!open || open.c !== shut.c || !open.open || !open.n) continue;
        if (shut.c === '~' ? open.n === shut.n
            : !((open.shut || shut.open) && (open.all + shut.all) % 3 === 0
              && (open.all % 3 || shut.all % 3))) break;
      }
      if (k < stop) {
        bottom.set(kind, i);
        i++;
        continue;
      }
      const open = marks[k];
      const use = shut.c === '~' ? shut.n : open.n >= 2 && shut.n >= 2 ? 2 : 1;
      for (let d = k + 1; d < i; d++) marks[d] = null;
      open.n -= use;
      shut.n -= use;
      const a = open.pos, b = shut.pos;
      for (const node of [this.out[a], this.out[b]]) node.text = node.text.slice(use);
      if (full > a) {
        // There are too many in each other inside of it already.
        if (!shut.n) i++;
        continue;
      }
      const kids = this.out.slice(a + 1, b).filter(n => n.text !== '');
      const deep = kids.reduce((d, n) => Math.max(d, n.deep || 0), 0) + 1;
      const made = {type: shut.c === '~' ? 'del' : use === 2 ? 'strong' : 'em', kids, deep};
      const nodes = deep > DEEP ? kids : [made];
      this.out.splice(a + 1, b - a - 1, ...nodes);
      shut.pos = a + 1 + nodes.length;
      gone += b - shut.pos;
      if (deep >= DEEP) full = a;
      if (!shut.n) i++;
    }
    marks.length = from;
  }

  bracket() {
    const open = this.brackets.pop();
    this.at++;
    if (!open || !open.active) {
      this.text(']');
      return;
    }
    const link = this.target(open, this.at);
    if (!link) {
      this.text(']');
      return;
    }
    this.at = link.end;
    this.pair(open.marks);
    let kids = this.out.splice(open.pos).slice(1).filter(n => n.text !== '');
    if (!open.image) {
      // There is no link in a link.
      kids = kids.flatMap(n => n.type === 'link' ? n.kids : [n]);
      for (const b of this.brackets) if (!b.image) b.active = false;
    }
    this.out.push({type: open.image ? 'image' : 'link', url: link.url, title: link.title, kids});
  }

  // What is after the "]": "(url)", "[name]" or "[]", or nothing.
  target(open, at) {
    const s = this.s;
    if (s[at] === '(') {
      let i = at + 1 + blanks(s, at + 1);
      const url = destination(s, i);
      if (url) {
        i = url.end;
        const gap = blanks(s, i);
        const title = gap ? linkTitle(s, i + gap) : null;
        if (title) i = title.end;
        i += blanks(s, i);
        if (s[i] === ')') return {url: url.text, title: title && title.text, end: i + 1};
      }
    }
    const text = s.slice(open.at + 1, at - 1);
    const m = /\[((?:[^\\\[\]]|\\[\s\S]){0,999})\]/y;
    m.lastIndex = at;
    const r = m.exec(s);
    const end = r ? m.lastIndex : at;
    if (!(r && r[1]) && (text.length > 999 || /(?:^|[^\\])(?:\\\\)*\[/.test(text))) return null;
    const ref = this.blocks.refs.get(label(r && r[1] ? r[1] : text));
    return ref ? {url: ref.url, title: ref.title, end} : null;
  }
}

const blanks = (s, at) => /^[ \t\n]*/.exec(s.slice(at, at + 1000))[0].length;

function prevChar(s, at) {
  const low = s.charCodeAt(at - 1);
  return low >= 0xdc00 && low < 0xe000 && at > 1 ? s.slice(at - 2, at) : s[at - 1];
}

// HTML in a document {{{1

const words = s => new Set(s.split(' '));
const ALLOWED = words('h1 h2 h3 h4 h5 h6 br b i strong em a pre code img tt div ins del sup sub p picture source '
  + 'ol ul li table caption colgroup col thead tbody tfoot tr td th blockquote dl dt dd kbd q samp var hr ruby rt '
  + 'rp s strike summary details figure figcaption abbr bdo cite dfn mark small span time wbr center big u');
// These go with all that is in them.
const DROPPED = words('script style title textarea iframe noscript noembed noframes template xmp plaintext math object');
const VOID = words('br hr img source wbr col');
const ATTRS = words('align alt title width height id name lang dir valign colspan rowspan open start type value '
  + 'reversed datetime cite media border cellpadding cellspacing href src srcset');
// A tag that closes others that are still open, and where to stop looking.
const CLOSES = {
  li: ['li', 'ul ol'], dt: ['dt dd', 'dl'], dd: ['dt dd', 'dl'], tr: ['tr td th', 'table'],
  td: ['td th', 'tr table'], th: ['td th', 'tr table'], thead: ['tr td th thead tbody tfoot', 'table'],
  tbody: ['tr td th thead tbody tfoot caption colgroup', 'table'],
  tfoot: ['tr td th thead tbody tfoot', 'table'],
};
const NOT_IN_P = words('h1 h2 h3 h4 h5 h6 pre div p ol ul table blockquote dl hr details figure center');

const HTML_TOKEN = new RegExp(`<!--[\\s\\S]*?(?:-->|$)|<[!?][^>]*>|<(/?)(${NAME})((?:${ATTR})*)\\s*/?>|[^<]+|<`, 'g');
const HTML_ATTR = /([a-zA-Z_:][a-zA-Z0-9:._-]*)(?:\s*=\s*(?:"([^"]*)"|'([^']*)'|([^"'=<>`\s]+)))?/g;

// The tree {{{1

// Where things are added.  HTML can open an element in one block of a document
// and close it in another, but not outside of what it is in.
class Place {
  constructor(kids) {
    this.base = kids;
    this.open = [];
    this.dropping = '';
  }
  get kids() {
    return this.open.length ? this.open[this.open.length - 1].kids : this.base;
  }
  add(node) {
    if (this.dropping) return;
    const kids = this.kids;
    if (typeof node === 'string' && typeof kids[kids.length - 1] === 'string') kids[kids.length - 1] += node;
    else if (node !== '') kids.push(node);
  }
}

class Tree {
  constructor(blocks, options) {
    this.blocks = blocks;
    this.options = options;
    this.ids = new Map();
    this.used = [];       // the footnotes, in the order of their use
  }

  build() {
    const out = [];
    this.fill(out, this.blocks.doc.kids, false);
    if (this.used.length) out.push(this.footnotes());
    return out;
  }

  fill(kids, nodes, tight) {
    const place = new Place(kids);
    for (const node of nodes) this.block(place, node, tight);
  }

  el(tag, attrs, kids) {
    return {tag, attrs: attrs || {}, kids: kids || []};
  }

  block(place, node, tight) {
    switch (node.type) {
      case 'para': {
        const kids = this.inline(node.text.trimEnd());
        if (node.box) kids.unshift(node.box, ' ');
        if (!tight) place.add(this.el('p', {}, kids));
        else {
          if (place.kids.length) place.add('\n');
          for (const kid of kids) place.add(kid);
        }
        return;
      }
      case 'heading': {
        const kids = this.inline(node.text.trim());
        place.add(this.el('h' + node.level, {id: this.slug(textOf(kids))}, kids));
        return;
      }
      case 'hr':
        place.add(this.el('hr'));
        return;
      case 'code': {
        const lang = plain(node.info || '').split(/\s/)[0];
        if (this.options.code) place.add(this.options.code(node.text, lang));
        else place.add(this.el('pre', {}, [this.el('code', lang ? {class: 'language-' + lang} : {}, [node.text])]));
        return;
      }
      case 'html':
        if (this.options.raw) place.add({raw: node.text});
        else this.html(place, node.text);
        return;
      case 'quote': {
        const alert = this.alert(node);
        const box = alert ? this.el('div', {class: 'alert ' + alert}, [this.el('p', {class: 'alert-title'},
          [alert[0].toUpperCase() + alert.slice(1)])]) : this.el('blockquote');
        this.fill(box.kids, node.kids, false);
        place.add(box);
        return;
      }
      case 'list': {
        const list = this.el(node.ordered ? 'ol' : 'ul',
          node.ordered && node.first !== 1 ? {start: String(node.first)} : {});
        for (const item of node.kids) {
          const li = this.el('li');
          const box = this.task(item);
          if (box !== null) {
            li.attrs.class = 'task';
            const input = this.el('input', {type: 'checkbox', disabled: ''});
            if (box) input.attrs.checked = '';
            item.kids[0].box = input;
          }
          this.fill(li.kids, item.kids, node.tight);
          list.kids.push(li);
        }
        place.add(list);
        return;
      }
      case 'table': {
        const row = (cells, tag) => this.el('tr', {}, cells.map((c, i) =>
          this.el(tag, node.align[i] ? {align: node.align[i]} : {}, this.inline(c))));
        const table = this.el('table', {}, [this.el('thead', {}, [row(node.rows[0], 'th')])]);
        if (node.rows.length > 1)
          table.kids.push(this.el('tbody', {}, node.rows.slice(1).map(r => row(r, 'td'))));
        place.add(table);
      }
    }
  }

  // A quote that starts with "[!NOTE]".  Not in something else, as on GitHub.
  alert(node) {
    const first = node.kids[0];
    const m = node.parent.type === 'doc' && first && first.type === 'para' && ALERT.exec(first.text);
    if (!m) return '';
    const rest = first.text.slice(m[0].length);
    if (!rest.trim() && node.kids.length === 1) return '';
    if (rest.trim()) first.text = rest;
    else node.kids.shift();
    return m[1].toLowerCase();
  }

  // Whether an item has a box: null for no, or if that is checked.
  task(item) {
    const first = item.kids[0];
    const m = first && first.type === 'para' && /^\[([ xX])\][ \t]+(?=\S)/.exec(first.text);
    if (!m) return null;
    first.text = first.text.slice(m[0].length);
    return m[1] !== ' ';
  }

  slug(text) {
    const s = text.trim().toLowerCase().replace(/[^\p{L}\p{M}\p{N}\p{Pc}\- ]/gu, '').replace(/ /g, '-');
    let id = s, n = this.ids.get(s) || 0;
    while (this.ids.has(id)) id = `${s}-${++n}`;
    this.ids.set(s, n);
    if (id !== s) this.ids.set(id, 0);
    return id;
  }

  footnotes() {
    const list = this.el('ol');
    // One can use another one, then the list gets longer.
    for (let i = 0; i < this.used.length; i++) {
      const note = this.used[i];
      const li = this.el('li', {id: 'fn-' + (i + 1)});
      this.fill(li.kids, this.blocks.notes.get(note.label).kids, false);
      note.li = li;
      list.kids.push(li);
    }
    for (const [i, note] of this.used.entries()) {
      let last = note.li.kids[note.li.kids.length - 1];
      if (!last || last.tag !== 'p') note.li.kids.push(last = this.el('p'));
      for (let n = 1; n <= note.count; n++)
        last.kids.push(' ', this.el('a', {href: `#fnref-${i + 1}${n > 1 ? '-' + n : ''}`, class: 'back',
          'aria-label': 'Back to the text'}, ['\u21a9']));
    }
    return this.el('section', {class: 'footnotes'}, [list]);
  }

  inline(text) {
    return this.inlines(new Inlines(text, this.blocks).parse());
  }

  inlines(nodes) {
    const out = [];
    const place = new Place(out);
    for (const node of join(nodes))
      switch (node.type) {
        case 'text':
          if (node.mark) place.add(node.text);
          else for (const part of this.extras(node.text)) place.add(part);
          break;
        case 'soft': place.add('\n'); break;
        case 'br': place.add(this.el('br')); break;
        case 'code': place.add(this.el('code', {}, [node.text])); break;
        case 'em': case 'strong': case 'del':
          place.add(this.el(node.type, {}, this.inlines(node.kids)));
          break;
        case 'html':
          if (this.options.raw) place.add({raw: node.text});
          else this.html(place, node.text);
          break;
        case 'ref': {
          let n = this.used.findIndex(u => u.label === node.label);
          if (n < 0) n = this.used.push({label: node.label, count: 0}) - 1;
          const count = ++this.used[n].count;
          place.add(this.el('sup', {}, [this.el('a', {href: '#fn-' + (n + 1), class: 'footnote',
            id: `fnref-${n + 1}${count > 1 ? '-' + count : ''}`}, [String(n + 1)])]));
          break;
        }
        case 'link': {
          const kids = this.inlines(node.kids);
          const attrs = this.link(node.url);
          if (attrs && node.title !== null) attrs.title = node.title;
          if (attrs) place.add(this.el('a', attrs, kids));
          else for (const kid of kids) place.add(kid);
          break;
        }
        case 'image':
          place.add(this.image({src: node.url, alt: textOf(this.inlines(node.kids)),
            ...(node.title !== null ? {title: node.title} : {})}));
      }
    return out;
  }

  link(url) {
    if (this.options.link) return this.options.link(url);
    return {href: url};
  }

  image(attrs) {
    if (!this.options.image) return this.el('img', attrs);
    const src = this.options.image(attrs.src || '');
    if (src !== null) return this.el('img', {...attrs, src});
    return this.el('span', {class: 'no-image', title: attrs.src || ''}, [attrs.alt || 'image']);
  }

  // Emoji by their name, and mail addresses.
  extras(text) {
    const out = [];
    const find = /:([a-z0-9_+-]+):|(?<![\w.+-])(?:mailto:)?[\w.+-]+@[A-Za-z0-9_-]+(?:\.[A-Za-z0-9_-]+)+/g;
    let from = 0, m;
    while ((m = find.exec(text))) {
      let node = null, length = m[0].length;
      if (m[1]) {
        node = EMOJI.get(m[1]);
        // The last ":" can be the first one of the next name.
        if (!node) {
          find.lastIndex = m.index + length - 1;
          continue;
        }
      } else if (!/[-_]$/.test(m[0]) && !/^[-_]/.test(text.slice(m.index + length))) {
        node = this.el('a', this.link('mailto:' + m[0].replace(/^mailto:/, '')), [m[0]]);
      } else continue;
      out.push(text.slice(from, m.index), node);
      from = m.index + length;
    }
    out.push(text.slice(from));
    return out;
  }

  html(place, text) {
    for (const m of text.matchAll(HTML_TOKEN)) {
      const tag = (m[2] || '').toLowerCase();
      if (place.dropping) {
        if (m[1] && tag === place.dropping) place.dropping = '';
        continue;
      }
      if (!tag) {
        if (!/^<[!?]/.test(m[0])) place.add(plainHtml(m[0]));
        continue;
      }
      if (DROPPED.has(tag)) {
        if (!m[1]) place.dropping = tag;
        continue;
      }
      if (!ALLOWED.has(tag)) continue;
      if (m[1]) {
        const at = place.open.map(e => e.tag).lastIndexOf(tag);
        if (at >= 0) place.open.length = at;
        continue;
      }
      this.closeFor(place, tag);
      const node = this.htmlElement(tag, m[3] || '');
      place.add(node);
      if (!VOID.has(tag) && place.open.length < DEEP) place.open.push(node);
    }
  }

  closeFor(place, tag) {
    const open = place.open;
    const rule = CLOSES[tag];
    if (rule) {
      const shut = words(rule[0]), stop = words(rule[1]);
      for (let i = open.length - 1; i >= 0 && !stop.has(open[i].tag); i--)
        if (shut.has(open[i].tag)) open.length = i;
    }
    if (NOT_IN_P.has(tag) && open.length && open[open.length - 1].tag === 'p') open.pop();
  }

  htmlElement(tag, text) {
    const attrs = {};
    for (const m of text.matchAll(HTML_ATTR)) {
      const name = m[1].toLowerCase();
      if (ATTRS.has(name) && !(name in attrs)) attrs[name] = plainHtml(m[2] ?? m[3] ?? m[4] ?? '');
    }
    const {href, src, srcset} = attrs;
    delete attrs.href;
    delete attrs.src;
    delete attrs.srcset;
    if (tag === 'a') return this.el('a', {...attrs, ...(href !== undefined && this.link(href))});
    if (tag === 'img') return this.image({...attrs, src});
    if (tag === 'source' && srcset) {
      const list = srcset.split(',').map(part => {
        const [url, size] = part.trim().split(/\s+/);
        const real = this.options.image ? this.options.image(url) : url;
        return real === null ? '' : real + (size ? ' ' + size : '');
      }).filter(part => part);
      if (list.length) attrs.srcset = list.join(', ');
    }
    return this.el(tag, attrs);
  }
}

const plainHtml = s => s.replace(/&(?:#[xX][0-9a-fA-F]{1,6}|#[0-9]{1,7}|[A-Za-z][A-Za-z0-9]{1,31});/g,
  all => decode(all) || all);

// Put text that is next to each other together, for what looks at all of it.
// Only characters that were written as such count: not "\:smile:".
function join(nodes) {
  const out = [];
  for (const node of nodes) {
    const last = out[out.length - 1];
    const same = node.type === 'text' && last && last.type === 'text';
    // What is left of a run of "_" is text again.
    const open = node.type === 'text' && (!node.mark || /^[_~]+$/.test(node.text));
    if (same && open && !last.mark) last.text += node.text;
    else out.push(node.type === 'text' ? {type: 'text', text: node.text, mark: !open} : node);
  }
  return out;
}

function textOf(kids) {
  return kids.map(k => typeof k === 'string' ? k : k.raw !== undefined ? ''
    : k.tag === 'img' ? k.attrs.alt || '' : textOf(k.kids)).join('');
}

// Emoji {{{1

// The names that GitHub has for the ones that are used most, in pairs.
const EMOJI = new Map(`
smile 😄 smiley 😃 grinning 😀 grin 😁 laughing 😆 satisfied 😆 sweat_smile 😅 rofl 🤣 joy 😂 slightly_smiling_face 🙂
upside_down_face 🙃 wink 😉 blush 😊 innocent 😇 heart_eyes 😍 star_struck 🤩 kissing_heart 😘 kissing 😗 yum 😋
stuck_out_tongue 😛 stuck_out_tongue_winking_eye 😜 zany_face 🤪 money_mouth_face 🤑 hugs 🤗 shushing_face 🤫 thinking 🤔
zipper_mouth_face 🤐 raised_eyebrow 🤨 neutral_face 😐 expressionless 😑 no_mouth 😶 smirk 😏 unamused 😒 roll_eyes 🙄
grimacing 😬 lying_face 🤥 relieved 😌 pensive 😔 sleepy 😪 drooling_face 🤤 sleeping 😴 mask 😷 face_with_thermometer 🤒
nauseated_face 🤢 sneezing_face 🤧 hot_face 🥵 cold_face 🥶 dizzy_face 😵 exploding_head 🤯 cowboy_hat_face 🤠
partying_face 🥳 sunglasses 😎 nerd_face 🤓 monocle_face 🧐 confused 😕 worried 😟 slightly_frowning_face 🙁 open_mouth 😮
hushed 😯 astonished 😲 flushed 😳 pleading_face 🥺 frowning 😦 anguished 😧 fearful 😨 cold_sweat 😰 cry 😢 sob 😭
scream 😱 confounded 😖 persevere 😣 disappointed 😞 sweat 😓 weary 😩 tired_face 😫 yawning_face 🥱 triumph 😤 rage 😡
pout 😡 angry 😠 smiling_imp 😈 imp 👿 skull 💀 poop 💩 hankey 💩 shit 💩 clown_face 🤡 ghost 👻 alien 👽
space_invader 👾 robot 🤖 see_no_evil 🙈 hear_no_evil 🙉 speak_no_evil 🙊 heart ❤️ orange_heart 🧡 yellow_heart 💛
green_heart 💚 blue_heart 💙 purple_heart 💜 black_heart 🖤 white_heart 🤍 broken_heart 💔 two_hearts 💕 sparkling_heart 💖
heartpulse 💗 revolving_hearts 💞 100 💯 anger 💢 boom 💥 collision 💥 dizzy 💫 sweat_drops 💦 dash 💨 hole 🕳️ bomb 💣
speech_balloon 💬 thought_balloon 💭 zzz 💤 wave 👋 raised_hand ✋ hand ✋ ok_hand 👌 pinching_hand 🤏 v ✌️
crossed_fingers 🤞 metal 🤘 call_me_hand 🤙 point_left 👈 point_right 👉 point_up_2 👆 point_down 👇 point_up ☝️
+1 👍 thumbsup 👍 -1 👎 thumbsdown 👎 fist ✊ facepunch 👊 punch 👊 clap 👏 raised_hands 🙌 open_hands 👐
handshake 🤝 pray 🙏 writing_hand ✍️ nail_care 💅 selfie 🤳 muscle 💪 ear 👂 nose 👃 brain 🧠 eyes 👀 eye 👁️ tongue 👅
lips 👄 baby 👶 boy 👦 girl 👧 man 👨 woman 👩 older_man 👴 older_woman 👵 facepalm 🤦 shrug 🤷 cop 👮 detective 🕵️
construction_worker 👷 technologist 🧑‍💻 man_technologist 👨‍💻 woman_technologist 👩‍💻 artist 🧑‍🎨 astronaut 🧑‍🚀 ninja 🥷
superhero 🦸 mage 🧙 zombie 🧟 running 🏃 walking 🚶 dancer 💃 footprints 👣 dog 🐶 cat 🐱 mouse 🐭 hamster 🐹 rabbit 🐰
fox_face 🦊 bear 🐻 panda_face 🐼 koala 🐨 tiger 🐯 lion 🦁 cow 🐮 pig 🐷 frog 🐸 monkey_face 🐵 monkey 🐒 chicken 🐔
penguin 🐧 bird 🐦 duck 🦆 eagle 🦅 owl 🦉 wolf 🐺 horse 🐴 unicorn 🦄 bee 🐝 honeybee 🐝 bug 🐛 butterfly 🦋 snail 🐌
beetle 🪲 ant 🐜 spider 🕷️ spider_web 🕸️ scorpion 🦂 turtle 🐢 snake 🐍 lizard 🦎 dragon 🐉 octopus 🐙 squid 🦑 shrimp 🦐
crab 🦀 lobster 🦞 tropical_fish 🐠 fish 🐟 dolphin 🐬 whale 🐳 whale2 🐋 shark 🦈 crocodile 🐊 elephant 🐘 camel 🐫
llama 🦙 goat 🐐 sheep 🐑 rooster 🐓 otter 🦦 sloth 🦥 hedgehog 🦔 feet 🐾 cactus 🌵 christmas_tree 🎄 evergreen_tree 🌲
deciduous_tree 🌳 palm_tree 🌴 seedling 🌱 herb 🌿 shamrock ☘️ four_leaf_clover 🍀 bamboo 🎍 leaves 🍃 fallen_leaf 🍂
maple_leaf 🍁 mushroom 🍄 shell 🐚 bouquet 💐 tulip 🌷 rose 🌹 sunflower 🌻 cherry_blossom 🌸 earth_africa 🌍
earth_americas 🌎 earth_asia 🌏 globe_with_meridians 🌐 world_map 🗺️ full_moon 🌕 new_moon 🌑 crescent_moon 🌙 star ⭐
star2 🌟 sparkles ✨ zap ⚡ comet ☄️ fire 🔥 tornado 🌪️ rainbow 🌈 sunny ☀️ partly_sunny ⛅ cloud ☁️ cloud_with_rain 🌧️
snowflake ❄️ snowman ⛄ wind_face 🌬️ droplet 💧 ocean 🌊 umbrella ☔ green_apple 🍏 apple 🍎 pear 🍐 tangerine 🍊 lemon 🍋
banana 🍌 watermelon 🍉 grapes 🍇 strawberry 🍓 cherries 🍒 peach 🍑 pineapple 🍍 coconut 🥥 tomato 🍅 avocado 🥑
eggplant 🍆 broccoli 🥦 cucumber 🥒 hot_pepper 🌶️ corn 🌽 carrot 🥕 potato 🥔 garlic 🧄 onion 🧅 bread 🍞 croissant 🥐
cheese 🧀 egg 🥚 bacon 🥓 pancakes 🥞 hamburger 🍔 fries 🍟 pizza 🍕 hotdog 🌭 sandwich 🥪 taco 🌮 burrito 🌯 ramen 🍜
spaghetti 🍝 curry 🍛 sushi 🍣 rice 🍚 icecream 🍦 doughnut 🍩 cookie 🍪 birthday 🎂 cake 🍰 pie 🥧 chocolate_bar 🍫 candy 🍬
lollipop 🍭 honey_pot 🍯 popcorn 🍿 salt 🧂 coffee ☕ tea 🍵 beer 🍺 beers 🍻 clinking_glasses 🥂 wine_glass 🍷 cocktail 🍸
tropical_drink 🍹 champagne 🍾 soccer ⚽ basketball 🏀 football 🏈 baseball ⚾ tennis 🎾 8ball 🎱 golf ⛳ trophy 🏆
medal_sports 🏅 1st_place_medal 🥇 2nd_place_medal 🥈 3rd_place_medal 🥉 dart 🎯 video_game 🎮 joystick 🕹️ game_die 🎲
jigsaw 🧩 chess_pawn ♟️ art 🎨 performing_arts 🎭 microphone 🎤 headphones 🎧 musical_note 🎵 notes 🎶 musical_keyboard 🎹
guitar 🎸 violin 🎻 trumpet 🎺 drum 🥁 clapper 🎬 ticket 🎫 circus_tent 🎪 tada 🎉 confetti_ball 🎊 balloon 🎈 gift 🎁
ribbon 🎀 car 🚗 taxi 🚕 bus 🚌 truck 🚚 tractor 🚜 racing_car 🏎️ motorcycle 🏍️ bike 🚲 ambulance 🚑 fire_engine 🚒
police_car 🚓 rotating_light 🚨 traffic_light 🚥 vertical_traffic_light 🚦 construction 🚧 stop_sign 🛑 fuelpump ⛽ train 🚋
bullettrain_side 🚄 metro 🚇 airplane ✈️ helicopter 🚁 rocket 🚀 flying_saucer 🛸 artificial_satellite 🛰️ anchor ⚓ sailboat ⛵
ship 🚢 house 🏠 house_with_garden 🏡 office 🏢 hospital 🏥 bank 🏦 hotel 🏨 school 🏫 factory 🏭 building_construction 🏗️
bricks 🧱 statue_of_liberty 🗽 tent ⛺ camping 🏕️ mountain ⛰️ volcano 🌋 desert_island 🏝️ city_sunset 🌆 bridge_at_night 🌉
watch ⌚ iphone 📱 computer 💻 desktop_computer 🖥️ keyboard ⌨️ computer_mouse 🖱️ printer 🖨️ minidisc 💽 floppy_disk 💾 cd 💿
dvd 📀 camera 📷 video_camera 📹 movie_camera 🎥 telephone ☎️ phone ☎️ tv 📺 radio 📻 stopwatch ⏱️ timer_clock ⏲️
alarm_clock ⏰ hourglass ⌛ hourglass_flowing_sand ⏳ satellite 📡 battery 🔋 electric_plug 🔌 bulb 💡 flashlight 🔦 candle 🕯️
wastebasket 🗑️ money_with_wings 💸 dollar 💵 moneybag 💰 credit_card 💳 gem 💎 balance_scale ⚖️ toolbox 🧰 wrench 🔧
hammer 🔨 hammer_and_wrench 🛠️ hammer_and_pick ⚒️ pick ⛏️ nut_and_bolt 🔩 gear ⚙️ chains ⛓️ magnet 🧲 gun 🔫 axe 🪓
ladder 🪜 knife 🔪 shield 🛡️ crystal_ball 🔮 test_tube 🧪 petri_dish 🧫 dna 🧬 telescope 🔭 microscope 🔬 pill 💊 syringe 💉
drop_of_blood 🩸 stethoscope 🩺 broom 🧹 basket 🧺 soap 🧼 sponge 🧽 toilet 🚽 shower 🚿 key 🔑 old_key 🗝️ door 🚪 chair 🪑
bed 🛏️ teddy_bear 🧸 shopping_cart 🛒 envelope ✉️ email 📧 e-mail 📧 incoming_envelope 📨 mailbox 📫 package 📦 label 🏷️
postbox 📮 scroll 📜 page_with_curl 📃 page_facing_up 📄 bookmark_tabs 📑 bar_chart 📊 chart_with_upwards_trend 📈
chart_with_downwards_trend 📉 spiral_notepad 🗒️ calendar 📆 date 📅 card_index 📇 file_cabinet 🗄️ clipboard 📋 file_folder 📁
open_file_folder 📂 card_index_dividers 🗂️ newspaper 📰 notebook 📓 ledger 📒 closed_book 📕 green_book 📗 blue_book 📘
orange_book 📙 books 📚 book 📖 open_book 📖 bookmark 🔖 link 🔗 paperclip 📎 paperclips 🖇️ triangular_ruler 📐
straight_ruler 📏 pushpin 📌 round_pushpin 📍 scissors ✂️ pen 🖊️ fountain_pen 🖋️ black_nib ✒️ paintbrush 🖌️ crayon 🖍️
memo 📝 pencil 📝 pencil2 ✏️ mag 🔍 mag_right 🔎 lock 🔒 unlock 🔓 closed_lock_with_key 🔐 lock_with_ink_pen 🔏 bell 🔔
no_bell 🔕 loudspeaker 📢 mega 📣 speaker 🔈 mute 🔇 white_check_mark ✅ heavy_check_mark ✔️ ballot_box_with_check ☑️ x ❌
negative_squared_cross_mark ❎ heavy_multiplication_x ✖️ heavy_plus_sign ➕ heavy_minus_sign ➖ heavy_division_sign ➗
infinity ♾️ exclamation ❗ heavy_exclamation_mark ❗ question ❓ grey_question ❔ grey_exclamation ❕ bangbang ‼️ interrobang ⁉️
warning ⚠️ no_entry ⛔ no_entry_sign 🚫 radioactive ☢️ biohazard ☣️ children_crossing 🚸 recycle ♻️ beginner 🔰 trident 🔱
fleur_de_lis ⚜️ information_source ℹ️ ok 🆗 new 🆕 free 🆓 up 🆙 cool 🆒 sos 🆘 top 🔝 soon 🔜 back 🔙 end 🔚 on 🔛
arrow_up ⬆️ arrow_down ⬇️ arrow_left ⬅️ arrow_right ➡️ arrow_upper_right ↗️ arrow_lower_right ↘️ arrow_lower_left ↙️
arrow_upper_left ↖️ arrow_up_down ↕️ left_right_arrow ↔️ leftwards_arrow_with_hook ↩️ arrow_right_hook ↪️
arrow_heading_up ⤴️ arrow_heading_down ⤵️ arrows_clockwise 🔃 arrows_counterclockwise 🔄 repeat 🔁 twisted_rightwards_arrows 🔀
arrow_forward ▶️ arrow_backward ◀️ fast_forward ⏩ rewind ⏪ pause_button ⏸️ stop_button ⏹️ record_button ⏺️
zero 0️⃣ one 1️⃣ two 2️⃣ three 3️⃣ four 4️⃣ five 5️⃣ six 6️⃣ seven 7️⃣ eight 8️⃣ nine 9️⃣ keycap_ten 🔟 hash #️⃣ asterisk *️⃣
1234 🔢 abc 🔤 copyright ©️ registered ®️ tm ™️ red_circle 🔴 orange_circle 🟠 yellow_circle 🟡 green_circle 🟢
large_blue_circle 🔵 purple_circle 🟣 brown_circle 🟤 black_circle ⚫ white_circle ⚪ red_square 🟥 orange_square 🟧
yellow_square 🟨 green_square 🟩 blue_square 🟦 purple_square 🟪 black_large_square ⬛ white_large_square ⬜
small_red_triangle 🔺 small_red_triangle_down 🔻 small_orange_diamond 🔸 small_blue_diamond 🔹 large_orange_diamond 🔶
large_blue_diamond 🔷 radio_button 🔘 checkered_flag 🏁 triangular_flag_on_post 🚩 crossed_flags 🎌 black_flag 🏴
white_flag 🏳️ rainbow_flag 🏳️‍🌈 pirate_flag 🏴‍☠️ us 🇺🇸 gb 🇬🇧 uk 🇬🇧 eu 🇪🇺 de 🇩🇪 fr 🇫🇷 es 🇪🇸 it 🇮🇹 jp 🇯🇵 kr 🇰🇷 cn 🇨🇳
ru 🇷🇺 brazil 🇧🇷 canada 🇨🇦 india 🇮🇳 ukraine 🇺🇦 crown 👑 tophat 🎩 mortar_board 🎓 eyeglasses 👓 goggles 🥽 lab_coat 🥼
safety_vest 🦺 necktie 👔 shirt 👕 jeans 👖 dress 👗 briefcase 💼 school_satchel 🎒 handbag 👜 umbrella ☔ lipstick 💄 ring 💍
`.trim().split(/\s+/).map((name, i, all) => [name, all[i + 1]]).filter((_, i) => i % 2 === 0));

// }}}

  return {
    // "options": code(text, lang) makes the node of code, link(url) gives the
    // attributes of a link or null, image(url) gives the address of an image
    // or null, entity("&name;") gives the character or null.  With "raw" HTML
    // is left as it is, only for the tests.
    render(text, options = {}) {
      entity = options.entity || (() => null);
      return new Tree(new Blocks(text.replace(/^\ufeff/, '')), options).build();
    },
    textOf,
  };
})();

if (typeof module !== 'undefined') module.exports = Markdown;

// vim: sw=2 ts=8 et fdm=marker
