// aVim: put in an HTML file that is shown by ":preview", see "An HTML file" in
// page.js.  The page must not notice it.
//
// Maintainer:	Luiz Parente
// Last Change:	2027 Jan 02

'use strict';

(() => {

document.currentScript.remove();

// Not for a page in this page, or one in a window of its own.
if (parent === window || parent !== top) return;

const tell = () => parent.postMessage({avim: location.pathname}, '*');

// Load a style sheet again.  The old one stays until the new one is there.
function renew(link) {
  const next = link.cloneNode();
  const url = new URL(link.href);
  url.searchParams.set('avim', Date.now());
  next.href = url.href;
  next.onload = next.onerror = () => link.remove();
  link.after(next);
}

function styles(files) {
  const top = location.pathname.split('/', 2).join('/') + '/';
  const links = [...document.querySelectorAll('link[rel~="stylesheet" i][href]')];
  const found = files.map(file => links.filter(link => {
    const url = new URL(link.href);
    if (url.origin !== location.origin) return false;
    const path = decodeURIComponent(url.pathname);
    // One with a slash at the start was looked for.
    return path.startsWith(top) ? path === top + file : ('/' + file).endsWith(path);
  }));
  // One that another one imports: only loading all of it helps.
  if (found.some(f => !f.length)) return false;
  new Set(found.flat()).forEach(renew);
  return true;
}

addEventListener('message', e => {
  if (e.source !== parent || !e.data || typeof e.data.avim !== 'string') return;
  // Not for the page.
  e.stopImmediatePropagation();
  if (e.data.avim === 'css' && styles(e.data.css)) tell();
  // The browser keeps the place.
  else location.reload();
});

// Many sites do not want to be in a frame: open them in a tab.
addEventListener('click', e => {
  const a = e.target.closest && e.target.closest('a[href]');
  if (e.defaultPrevented || !a || a.target || !/^https?:$/.test(a.protocol) || a.origin === location.origin) return;
  a.target = '_blank';
  setTimeout(() => a.removeAttribute('target'));
});

// Back to a page that the browser kept.
addEventListener('pageshow', e => {
  if (e.persisted) tell();
});

tell();

})();

// vim: sw=2 ts=8 et
