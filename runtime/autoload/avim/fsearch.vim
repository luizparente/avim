vim9script

# aVim: the File Search dialog
#
# Maintainer:	Luiz Parente
# Last Change:	2026 Dec 17
#
# A modal dialog in the middle of the screen with a drop shadow, the same
# shape as the Search dialog:
#
#   Files in project.
#
#   Query
#   bar|
#
#   Files  (1)
#   src/bar.c
#
# The query is a literal substring of a relative path.  The text of a file is
# not a match.  The files are the ones of the File Explorer: the current
# directory, hidden files included, the ".git" directory not, outside a
# repository too.  See ":help avim-file-search".

const PROP_TYPES = [
  'AvimDlgTitle', 'AvimDlgLabel', 'AvimDlgLabelFocus', 'AvimDlgBox',
  'AvimDlgDim', 'AvimDlgErr', 'AvimDlgInput', 'AvimDlgMatch',
]
const TOP_TYPES = ['AvimDlgSel', 'AvimDlgSelNC', 'AvimDlgCursor']

# At most this many files.  The label says so when the search stopped there.
const HIT_CAP = 80

var dialog = 0
var shadow = 0
# 0 is the query, 1 is the file list.
var focus = 0
var query = ''
var qcol = 0
var draft = ''
var root = ''
# Relative paths, filled by the walk, sorted once the walk is done.
var files: list<string> = []
var hits: list<dict<any>> = []
var fcur = 0
var ftop = 0
var cw = 0
var hf = 0
var status = ''
var status_error = false
var capped = false
var walking = false
var scanning = false
var scan_pending = false
var walk_timer = 0
var query_timer = 0
var scan_timer = 0
var scan_i = 0
# The directory being listed, and how far readdir() has been consumed.
var stack: list<string> = []
var pend_dir = ''
var pend_names: list<string> = []
var pend_i = 0
var was_terminal = false
var saved_t_ve = ''
var cursor_hidden = false

def HideCursor()
  if cursor_hidden
    return
  endif
  saved_t_ve = &t_ve
  &t_ve = ''
  cursor_hidden = true
enddef

def ShowCursor()
  if !cursor_hidden
    return
  endif
  &t_ve = saved_t_ve
  cursor_hidden = false
enddef

def StopTimers()
  if walk_timer != 0
    timer_stop(walk_timer)
    walk_timer = 0
  endif
  if query_timer != 0
    timer_stop(query_timer)
    query_timer = 0
  endif
  if scan_timer != 0
    timer_stop(scan_timer)
    scan_timer = 0
  endif
  walking = false
  scanning = false
  scan_pending = false
enddef

def Busy(): bool
  return walking || scanning || query_timer != 0
enddef

# Open the dialog.  "arg" is the query from ":fsearch".  Empty uses the text
# from the last time the dialog was open.
export def Open(arg: string = '')
  if dialog != 0 && !empty(popup_getpos(dialog))
    return
  endif
  StopTimers()
  if dialog != 0
    popup_close(dialog)
  endif
  if shadow != 0
    popup_close(shadow)
  endif
  dialog = 0
  shadow = 0
  if cursor_hidden
    ShowCursor()
    redraw
  endif
  if &columns < 40 || &lines < 18
    echohl ErrorMsg
    echomsg 'aVim: the window is too small for the file search dialog'
    echohl None
    return
  endif
  root = substitute(getcwd(), '[/\\]$', '', '')
  query = arg != '' ? arg : draft
  qcol = strchars(query)
  focus = 0
  files = []
  hits = []
  fcur = 0
  ftop = 0
  status = ''
  status_error = false
  capped = false
  scan_i = 0
  stack = ['']
  pend_dir = ''
  pend_names = []
  pend_i = 0
  was_terminal = mode() == 't'
  SetupHighlight()
  Measure()
  HideCursor()
  dialog = popup_create([''], {
    zindex: 300,
    line: 1,
    col: 1,
    pos: 'topleft',
    minwidth: cw,
    maxwidth: cw,
    minheight: DialogRows(),
    maxheight: DialogRows(),
    wrap: false,
    padding: [0, 1, 0, 1],
    border: [1, 1, 1, 1],
    borderchars: &encoding == 'utf-8'
          ? ['─', '│', '─', '│', '╭', '╮', '╯', '╰']
          : ['-', '|', '-', '|', '+', '+', '+', '+'],
    borderhighlight: ['AvimDlgBorder'],
    highlight: 'AvimDlgNormal',
    modal: true,
    mapping: false,
    drag: false,
    filter: Filter,
  })
  if dialog == 0
    ShowCursor()
    redraw
    return
  endif
  shadow = popup_create([''], {
    zindex: 299,
    pos: 'topleft',
    line: 1,
    col: 1,
    highlight: 'AvimDlgShadow',
    wrap: false,
  })
  Place()
  walking = true
  walk_timer = timer_start(1, WalkStep)
  if query != ''
    QueryChanged()
  endif
  Render()
  augroup avim_fsearch
    autocmd!
    autocmd VimResized * Resize()
  augroup END
enddef

export def Close()
  if dialog == 0 && shadow == 0
    if cursor_hidden
      ShowCursor()
      redraw
    endif
    StopTimers()
    return
  endif
  draft = query
  StopTimers()
  ShowCursor()
  if dialog != 0 && !empty(popup_getpos(dialog))
    popup_close(dialog)
  endif
  if shadow != 0 && !empty(popup_getpos(shadow))
    popup_close(shadow)
  endif
  dialog = 0
  shadow = 0
  augroup avim_fsearch
    autocmd!
  augroup END
  if was_terminal && mode() != 't' && &buftype == 'terminal'
    feedkeys('i', 'n')
  endif
  was_terminal = false
enddef

export def IsOpen(): bool
  return dialog != 0 && !empty(popup_getpos(dialog))
enddef

export def Popup(): number
  return dialog
enddef

export def Shadow(): number
  return shadow
enddef

# Drop the dialog and the remembered query.  Tests call this.
export def Reset()
  StopTimers()
  ShowCursor()
  if dialog != 0 && !empty(popup_getpos(dialog))
    popup_close(dialog)
  endif
  if shadow != 0 && !empty(popup_getpos(shadow))
    popup_close(shadow)
  endif
  dialog = 0
  shadow = 0
  draft = ''
  query = ''
  hits = []
  files = []
  status = ''
  augroup avim_fsearch
    autocmd!
  augroup END
enddef

# Layout {{{1

# Title, a blank, the query label, the query, a blank, the files label,
# and the status line.  The files use the rows in between.
const CHROME = 7

def DialogRows(): number
  return hf + CHROME
enddef

def Measure()
  cw = max([min([&columns - 12, 86]), 28])
  var room = &lines - 12
  hf = min([14, max([room - CHROME, 3])])
enddef

def Place()
  var outer_w = cw + 4
  var outer_h = DialogRows() + 2
  var line = max([1, (&lines - outer_h) / 2 + 1])
  var col = max([1, (&columns - outer_w) / 2 + 1])
  popup_setoptions(dialog, {line: line, col: col, pos: 'topleft'})
  popup_setoptions(shadow, {
    line: line + 1,
    col: col + 2,
    minwidth: outer_w,
    maxwidth: outer_w,
    minheight: outer_h,
    maxheight: outer_h,
  })
enddef

def Resize()
  if !IsOpen()
    return
  endif
  Measure()
  popup_setoptions(dialog, {
    minwidth: cw,
    maxwidth: cw,
    minheight: DialogRows(),
    maxheight: DialogRows(),
  })
  Place()
  KeepVisible()
  Render()
enddef

def SetupHighlight()
  highlight default AvimDlgNormal ctermfg=252 ctermbg=235 guifg=#abb2bf guibg=#1e2127
  highlight default AvimDlgBorder ctermfg=149 ctermbg=235 guifg=#b7c83d guibg=#1e2127
  highlight default AvimDlgShadow ctermfg=NONE ctermbg=232 guifg=NONE guibg=#050505
  highlight default AvimDlgTitle ctermfg=149 guifg=#b7c83d cterm=bold gui=bold
  highlight default AvimDlgLabel ctermfg=250 guifg=#abb2bf cterm=bold gui=bold
  highlight default AvimDlgLabelFocus ctermfg=149 guifg=#b7c83d cterm=bold gui=bold
  highlight default AvimDlgBox ctermfg=149 guifg=#b7c83d
  highlight default AvimDlgDim ctermfg=244 guifg=#7f848e
  highlight default AvimDlgErr ctermfg=204 guifg=#e06c75 cterm=bold gui=bold
  highlight default AvimDlgInput ctermbg=238 guibg=#2c313a
  highlight default AvimDlgSel ctermfg=16 ctermbg=149 guifg=#04200a guibg=#b7c83d cterm=bold gui=bold
  highlight default AvimDlgSelNC ctermbg=22 guibg=#14501a
  highlight default AvimDlgCursor ctermfg=16 ctermbg=149 guifg=#04200a guibg=#b7c83d
  highlight default AvimDlgMatch ctermfg=149 guifg=#b7c83d cterm=bold gui=bold
  for type in PROP_TYPES
    if empty(prop_type_get(type))
      prop_type_add(type, {highlight: type})
    endif
  endfor
  for type in TOP_TYPES
    if empty(prop_type_get(type))
      prop_type_add(type, {highlight: type, priority: 100})
    endif
  endfor
enddef

# Drawing {{{1

def Build(segs: list<list<string>>, overlay: string = ''): dict<any>
  var text = ''
  var props: list<dict<any>> = []
  for [t, type] in segs
    if type != '' && t != ''
      add(props, {col: strlen(text) + 1, length: strlen(t), type: type})
    endif
    text ..= t
  endfor
  if overlay != '' && text != ''
    add(props, {col: 1, length: strlen(text), type: overlay})
  endif
  return {text: text, props: props}
enddef

def Width(segs: list<list<string>>): number
  var w = 0
  for seg in segs
    w += strdisplaywidth(seg[0])
  endfor
  return w
enddef

def PadTo(text: string, w: number): string
  var dw = strdisplaywidth(text)
  return dw >= w ? text : text .. repeat(' ', w - dw)
enddef

# Shorten "text" to fit in "w" cells, keeping the end.
def Clip(text: string, w: number): string
  if w <= 0
    return ''
  endif
  if strdisplaywidth(text) <= w
    return text
  endif
  var s = text
  while strdisplaywidth(s) > w - 1 && s != ''
    s = strcharpart(s, 1)
  endwhile
  return (&encoding == 'utf-8' ? '…' : '<') .. s
enddef

def Ellipsis(): string
  return &encoding == 'utf-8' ? '…' : '...'
enddef

def Label(text: string, focused: bool, extra: string = ''): dict<any>
  return Build([[text, focused ? 'AvimDlgLabelFocus' : 'AvimDlgLabel'],
        [extra, 'AvimDlgDim']])
enddef

def QueryRow(): dict<any>
  var hoff = max([0, qcol - (cw - 2)])
  var line = PadTo(strcharpart(query, hoff, cw), cw)
  var d = Build([[line, '']], 'AvimDlgInput')
  if focus == 0
    var cc = qcol - hoff
    add(d.props, {col: byteidx(line, cc) + 1,
          length: max([1, strlen(strcharpart(line, cc, 1))]),
          type: 'AvimDlgCursor'})
  endif
  return d
enddef

# "at" and "mlen" are a byte offset and a byte length in "line".
def Snippet(line: string, at: number, mlen: number, width: number): list<list<string>>
  var pre = substitute(strpart(line, 0, at), '\t', ' ', 'g')
  var mid = substitute(strpart(line, at, mlen), '\t', ' ', 'g')
  var post = substitute(strpart(line, at + mlen), '\t', ' ', 'g')
  if width <= 0
    return []
  endif
  var ell = &encoding == 'utf-8' ? '…' : '<'
  var lead = ''
  var dropped = false
  while strdisplaywidth(lead .. pre .. mid .. post) > width && pre != ''
    pre = strcharpart(pre, 1)
    dropped = true
  endwhile
  if dropped
    lead = ell
    while strdisplaywidth(lead .. pre .. mid .. post) > width && pre != ''
      pre = strcharpart(pre, 1)
    endwhile
  endif
  while strdisplaywidth(lead .. pre .. mid .. post) > width && post != ''
    post = strcharpart(post, 0, strchars(post) - 1)
  endwhile
  while strdisplaywidth(lead .. pre .. mid) > width && mid != ''
    mid = strcharpart(mid, 0, strchars(mid) - 1)
  endwhile
  return [[lead .. pre, ''], [mid, mid == '' ? '' : 'AvimDlgMatch'], [post, '']]
enddef

def FileRow(idx: number): dict<any>
  var hit = hits[idx]
  var scroll = len(hits) > hf
  var sb_w = scroll ? 1 : 0
  var inner = cw - sb_w
  var segs: list<list<string>> = Snippet(hit.path, hit.at, hit.len, inner)
  var pad = inner - Width(segs)
  if pad > 0
    add(segs, [repeat(' ', pad), ''])
  endif
  if scroll
    var n = len(hits)
    var thumb = max([1, hf * hf / n])
    var pos = n > hf ? ftop * (hf - thumb) / (n - hf) : 0
    var row = idx - ftop
    var utf8 = &encoding == 'utf-8'
    var on = row >= pos && row < pos + thumb
    add(segs, [on ? (utf8 ? '█' : '#') : (utf8 ? '░' : '|'), 'AvimDlgDim'])
  endif
  var overlay = ''
  if idx == fcur
    overlay = focus == 1 ? 'AvimDlgSel' : 'AvimDlgSelNC'
  endif
  return Build(segs, overlay)
enddef

def HintRow(): dict<any>
  var text = ''
  if query == ''
    text = 'Type to search for a file name'
  elseif !Busy()
    text = 'No matches'
  endif
  return Build([[Clip(text, cw), 'AvimDlgDim']])
enddef

def FilesExtra(): string
  if query == ''
    return ''
  endif
  if Busy()
    return '  (searching' .. Ellipsis() .. ')'
  endif
  if capped
    return '  (showing the first ' .. HIT_CAP .. ')'
  endif
  return '  (' .. len(hits) .. ')'
enddef

def Render()
  if !IsOpen()
    return
  endif
  var rows: list<dict<any>> = []
  var name = fnamemodify(root, ':t')
  if name == ''
    name = root
  endif
  var title = 'Files in ' .. Clip(name, max([cw - 10, 4])) .. '.'
  add(rows, Build([[title, 'AvimDlgTitle']]))
  add(rows, Build([['', '']]))
  add(rows, Label('Query', focus == 0))
  add(rows, QueryRow())
  add(rows, Build([['', '']]))
  add(rows, Label('Files', focus == 1, FilesExtra()))
  for i in range(hf)
    var idx = ftop + i
    if idx < len(hits)
      add(rows, FileRow(idx))
    elseif i == 0 && len(hits) == 0
      add(rows, HintRow())
    else
      add(rows, Build([['', '']]))
    endif
  endfor
  add(rows, status == '' ? Build([['', '']])
        : Build([[Clip(status, cw), status_error ? 'AvimDlgErr' : 'AvimDlgDim']]))
  popup_settext(dialog, rows)
enddef

# Searching {{{1

# Where "query" occurs in "line", as [byte, byte length], or [-1, 0].
# Lower case ignores case.  Any upper case character does not.
def MatchSpan(line: string, q: string): list<number>
  if q == ''
    return [-1, 0]
  endif
  if q !=# tolower(q)
    var at = stridx(line, q)
    return at < 0 ? [-1, 0] : [at, strlen(q)]
  endif
  var low = tolower(line)
  var folded = tolower(q)
  if strlen(low) == strlen(line)
    var at = stridx(low, folded)
    return at < 0 ? [-1, 0] : [at, strlen(folded)]
  endif
  var qchars = strchars(q)
  var n = strchars(line)
  for i in range(max([0, n - qchars + 1]))
    var slice = strcharpart(line, i, qchars)
    if tolower(slice) ==# folded
      return [strlen(strcharpart(line, 0, i)), strlen(slice)]
    endif
  endfor
  return [-1, 0]
enddef

# True when the cap was reached and the caller should stop.
def ScanPath(rel: string): bool
  var span = MatchSpan(rel, query)
  if span[0] < 0
    return false
  endif
  add(hits, {path: rel, at: span[0], len: span[1]})
  if len(hits) >= HIT_CAP
    capped = true
    return true
  endif
  return false
enddef

def BeginScan()
  if scan_timer != 0
    timer_stop(scan_timer)
    scan_timer = 0
  endif
  if !IsOpen() || query == ''
    scanning = false
    scan_pending = false
    return
  endif
  if walking
    scan_pending = true
    scanning = true
    return
  endif
  scan_pending = false
  scan_i = 0
  hits = []
  fcur = 0
  ftop = 0
  capped = false
  scanning = true
  scan_timer = timer_start(1, ScanStep)
enddef

def ScanStep(_tid: number)
  scan_timer = 0
  if !IsOpen() || query == ''
    scanning = false
    return
  endif
  var budget = 16
  while budget > 0 && scan_i < len(files) && !capped
    if ScanPath(files[scan_i])
      break
    endif
    scan_i += 1
    budget -= 1
  endwhile
  if !capped && scan_i < len(files)
    scan_timer = timer_start(1, ScanStep)
  else
    scanning = false
  endif
  KeepVisible()
  Render()
enddef

def Debounced(_tid: number)
  query_timer = 0
  if !IsOpen()
    return
  endif
  BeginScan()
  Render()
enddef

def QueryChanged()
  hits = []
  fcur = 0
  ftop = 0
  capped = false
  status = ''
  status_error = false
  if scan_timer != 0
    timer_stop(scan_timer)
    scan_timer = 0
  endif
  if query_timer != 0
    timer_stop(query_timer)
    query_timer = 0
  endif
  scan_pending = false
  scanning = false
  if query == '' || !IsOpen()
    return
  endif
  scanning = true
  query_timer = timer_start(100, Debounced)
enddef

def WalkStep(_tid: number)
  walk_timer = 0
  if !IsOpen()
    walking = false
    return
  endif
  var budget = 80
  while budget > 0
    if pend_i >= len(pend_names)
      if empty(stack)
        break
      endif
      pend_dir = remove(stack, 0)
      var base = pend_dir == '' ? root : root .. '/' .. pend_dir
      try
        pend_names = readdir(base)
      catch
        pend_names = []
      endtry
      pend_i = 0
      continue
    endif
    var name = pend_names[pend_i]
    pend_i += 1
    budget -= 1
    if name == '' || name == '.' || name == '..'
      continue
    endif
    var rel = pend_dir == '' ? name : pend_dir .. '/' .. name
    var full = root .. '/' .. rel
    if isdirectory(full)
      if name != '.git' && getftype(full) != 'link'
        add(stack, rel)
      endif
    else
      add(files, rel)
    endif
  endwhile
  if !empty(stack) || pend_i < len(pend_names)
    walk_timer = timer_start(1, WalkStep)
    return
  endif
  walking = false
  sort(files)
  if scan_pending
    scan_pending = false
    BeginScan()
    Render()
  endif
enddef

# Keys {{{1

def KeepVisible()
  var n = len(hits)
  if n == 0
    fcur = 0
    ftop = 0
    return
  endif
  fcur = max([0, min([fcur, n - 1])])
  if fcur < ftop
    ftop = fcur
  elseif fcur >= ftop + hf
    ftop = fcur - hf + 1
  endif
  ftop = max([0, min([ftop, n - hf])])
enddef

def OpenHit()
  if len(hits) == 0
    return
  endif
  var hit = hits[fcur]
  var full = root .. '/' .. hit.path
  if !filereadable(full)
    status = hit.path .. ' is not a file anymore'
    status_error = true
    return
  endif
  Close()
  avim#OpenFile(full)
enddef

def FilesKey(key: string)
  var n = len(hits)
  if n == 0
    return
  endif
  if key == 'j' || key == "\<Down>" || key == "\<C-N>"
    fcur += 1
  elseif key == 'k' || key == "\<Up>" || key == "\<C-P>"
    fcur -= 1
  elseif key == "\<ScrollWheelDown>"
    fcur += 3
  elseif key == "\<ScrollWheelUp>"
    fcur -= 3
  elseif key == "\<PageDown>" || key == "\<C-F>"
    fcur += hf
  elseif key == "\<PageUp>" || key == "\<C-B>"
    fcur -= hf
  elseif key == 'g' || key == "\<Home>"
    fcur = 0
  elseif key == 'G' || key == "\<End>"
    fcur = n - 1
  elseif key == ' ' || key == "\<CR>" || key == "\<NL>"
    OpenHit()
  endif
enddef

def QueryKey(key: string)
  var before = strcharpart(query, 0, qcol)
  var after = strcharpart(query, qcol)
  var c = char2nr(key)
  var changed = false
  if key == "\<CR>" || key == "\<NL>"
    if len(hits) > 0
      focus = 1
      fcur = 0
      ftop = 0
    endif
  elseif key == "\<BS>" || key == "\<C-H>" || key == "\x7f"
    if qcol > 0
      query = strcharpart(before, 0, qcol - 1) .. after
      qcol -= 1
      changed = true
    endif
  elseif key == "\<Del>"
    if after != ''
      query = before .. strcharpart(after, 1)
      changed = true
    endif
  elseif key == "\<Left>"
    if qcol > 0
      qcol -= 1
    endif
  elseif key == "\<Right>"
    if after != ''
      qcol += 1
    endif
  elseif key == "\<Home>" || key == "\<C-A>"
    qcol = 0
  elseif key == "\<End>" || key == "\<C-E>"
    qcol = strchars(query)
  elseif key == "\<C-U>"
    query = after
    qcol = 0
    changed = true
  elseif key == "\<C-K>"
    query = before
    changed = true
  elseif key == "\<C-W>"
    var kept = substitute(substitute(before, '\s\+$', '', ''), '\S\+$', '', '')
    query = kept .. after
    qcol = strchars(kept)
    changed = true
  elseif c >= 32 && c != 127 && (c < 128 || c >= 160)
    var text = substitute(key, '[[:cntrl:]]', '', 'g')
    if text != ''
      query = before .. text .. after
      qcol += strchars(text)
      changed = true
    endif
  endif
  if changed
    QueryChanged()
  endif
enddef

def Filter(_id: number, key: string): bool
  if key == "\<Esc>" || key == "\<C-C>"
    Close()
    return true
  endif
  if key == "\<Tab>"
    focus = focus == 0 ? 1 : 0
  elseif key == "\<S-Tab>"
    focus = focus == 0 ? 1 : 0
  elseif focus == 0
    QueryKey(key)
  else
    FilesKey(key)
  endif
  if dialog != 0
    KeepVisible()
    Render()
  endif
  return true
enddef

# vim: sw=2 sts=2 et
