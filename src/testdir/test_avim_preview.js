// Used by test_avim_preview.vim: the Markdown of the preview.
//
//   node test_avim_preview.js {markdown.js} {output file}
//
// Writes what is wrong, and "done" at the end.

'use strict';

const Markdown = require(require('path').resolve(process.argv[2]));

const names = {amp: '&', lt: '<', copy: '\u00a9', quot: '"'};
const options = {
  entity: s => names[s.slice(1, -1)] || null,
  link: url => /^\s*javascript/i.test(url) ? null : {href: url},
  image: url => /^https?:/.test(url) ? null : url,
};
const escape = s => s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;');
const html = kids => kids.map(k => typeof k === 'string' ? escape(k)
  : `<${k.tag}${Object.entries(k.attrs).map(([a, v]) => ` ${a}="${escape(v)}"`).join('')}>`
    + (/^(?:br|hr|img|input|source)$/.test(k.tag) ? '' : html(k.kids) + `</${k.tag}>`)).join('');

const bad = [];

function check(text, want) {
  const got = html(Markdown.render(text, options));
  if (got !== want) bad.push(JSON.stringify(text), '  expected ' + JSON.stringify(want), '  but got  ' + JSON.stringify(got));
}

// Paragraphs and emphasis.
check('a\nb  \nc\\\nd', '<p>a\nb<br>c<br>d</p>');
check('*a* __b__ ***c*** a_b_c **a*', '<p><em>a</em> <strong>b</strong> <em><strong>c</strong></em> a_b_c *<em>a</em></p>');
check('~~a~~ ~b~ ~~~c~~~', '<p><del>a</del> <del>b</del> ~~~c~~~</p>');
check('`a` `` b`c `` `d', '<p><code>a</code> <code>b`c</code> `d</p>');
check('\\*a\\* &amp; &copy; &nope; &#65; 1 < 2', '<p>*a* &amp; \u00a9 &amp;nope; A 1 &lt; 2</p>');
// Headings have an address, as on GitHub.
check('# A b!\n## A b ##\nC *d*\n===', '<h1 id="a-b">A b!</h1><h2 id="a-b-1">A b</h2><h1 id="c-d">C <em>d</em></h1>');
check('#a\n\n---\n***', '<p>#a</p><hr><hr>');
// Lists.
check('- a\n- b\n  1. c\n\n3) d', '<ul><li>a</li><li>b<ol><li>c</li></ol></li></ul><ol start="3"><li>d</li></ol>');
check('- a\n\n- b', '<ul><li><p>a</p></li><li><p>b</p></li></ul>');
check('- [x] a\n- [ ] b\n- [y] c', '<ul><li class="task"><input type="checkbox" disabled="" checked=""> a</li>'
  + '<li class="task"><input type="checkbox" disabled=""> b</li><li>[y] c</li></ul>');
// Code.
check('```js x\na <b>\n\n  c\n```\n~~~\nd', '<pre><code class="language-js">a &lt;b&gt;\n\n  c\n</code></pre><pre><code>d\n</code></pre>');
check('    a  \n\n\tb\n\nc', '<pre><code>a  \n\nb\n</code></pre><p>c</p>');
check('---\ntitle: x\n---\na', '<pre><code class="language-yaml">title: x\n</code></pre><p>a</p>');
// Tables.
check('x\n| a | b |\n|:-:|--:|\n| `c\\|d` |\n| 1 | 2 | 3 |\n\ny', '<p>x</p><table><thead><tr><th align="center">a</th><th align="right">b</th></tr></thead>'
  + '<tbody><tr><td align="center"><code>c|d</code></td><td align="right"></td></tr>'
  + '<tr><td align="center">1</td><td align="right">2</td></tr></tbody></table><p>y</p>');
check('| a | b |\n|---|', '<p>| a | b |\n|---|</p>');
// Quotes, and the ones that are alerts.
check('> a\nb\n> > c', '<blockquote><p>a\nb</p><blockquote><p>c</p></blockquote></blockquote>');
check('> [!tip]\n> a', '<div class="alert tip"><p class="alert-title">Tip</p><p>a</p></div>');
check('> [!other]\n> a', '<blockquote><p>[!other]\na</p></blockquote>');
check('- > [!tip]\n  > a', '<ul><li><blockquote><p>[!tip]\na</p></blockquote></li></ul>');
// Links and images.
check('[a](b "c") [d][e] [e] [f]\n\n[e]: <g h> \'i\'', '<p><a href="b" title="c">a</a> <a href="g h" title="i">d</a> <a href="g h" title="i">e</a> [f]</p>');
check('[a [b](c)](d) ![*e*](f) ![g](http://h/i)', '<p>[a <a href="c">b</a>](d) <img src="f" alt="e"> <span class="no-image" title="http://h/i">g</span></p>');
check('<http://a.b> https://c.d/e_f_g. (www.h.i/j) me@k.l x@y', '<p><a href="http://a.b">http://a.b</a> <a href="https://c.d/e_f_g">https://c.d/e_f_g</a>. '
  + '(<a href="http://www.h.i/j">www.h.i/j</a>) <a href="mailto:me@k.l">me@k.l</a> x@y</p>');
check('a[^n] b[^n] c[^m]\n\n[^n]: d\n\n    e', '<p>a<sup><a href="#fn-1" class="footnote" id="fnref-1">1</a></sup> b<sup><a href="#fn-1" class="footnote" id="fnref-1-2">1</a></sup> c[^m]</p>'
  + '<section class="footnotes"><ol><li id="fn-1"><p>d</p><p>e <a href="#fnref-1" class="back" aria-label="Back to the text">\u21a9</a>'
  + ' <a href="#fnref-1-2" class="back" aria-label="Back to the text">\u21a9</a></p></li></ol></section>');
check(':rocket: :nope: `:rocket:` \\:rocket: 10:30:20', '<p>\u{1f680} :nope: <code>:rocket:</code> :rocket: 10:30:20</p>');
// HTML: only what is harmless, and it can be around other blocks.
check('<details open>\n<summary>S</summary>\n\n# T\n\n</details>\n\na', '<details open=""><summary>S</summary><h1 id="t">T</h1></details><p>a</p>'.replace('"><summary>', '">\n<summary>').replace('</summary>', '</summary>\n').replace('</details>', '</details>\n'));
check('a <b onclick="x">b</b> <kbd style="x" title="y">c</kbd> <blink>d</blink>', '<p>a <b>b</b> <kbd title="y">c</kbd> d</p>');
check('a<script>b</script>c <style>d</style><iframe src="e">f</iframe>', '<p>ac </p>');
check('<a href="javascript:x">a</a> [b](javascript:x) <img src="c" onerror="x">', '<p><a>a</a> b <img src="c"></p>');
check('- <div>\n- a\n\n</div>b', '<ul><li><div>\n</div></li><li>a</li></ul>b\n');
check('<table><tr><td>a<td>b<tr><td>c</table>', '<table><tr><td>a</td><td>b</td></tr><tr><td>c</td></tr></table>\n');
check('a <!-- <b> --> c', '<p>a  c</p>');

// Things that could take forever, or all of the stack.
const n = 5000;
for (const [name, text] of Object.entries({
  stars: '*a '.repeat(n), marks: '_a '.repeat(n) + 'a_ '.repeat(n), brackets: '['.repeat(n), links: '[a]('.repeat(n),
  ticks: Array.from({length: 300}, (_, i) => '`'.repeat(i + 1) + ' ').join(''), quotes: '>'.repeat(n) + 'a',
  lists: '- '.repeat(n) + 'a', comments: 'a <!-- '.repeat(n), divs: '<div>\n\n'.repeat(n), blanks: 'a' + ' '.repeat(n * 10) + 'b',
  table: '|a'.repeat(n) + '\n' + '|-'.repeat(n) + '\n|b',
})) {
  const start = Date.now();
  try {
    Markdown.render(text, options);
  } catch (e) {
    bad.push(name + ': ' + e.message);
  }
  if (Date.now() - start > 3000) bad.push(`${name} takes ${Date.now() - start} ms`);
}

require('fs').writeFileSync(process.argv[3], bad.concat('done').join('\n') + '\n');
