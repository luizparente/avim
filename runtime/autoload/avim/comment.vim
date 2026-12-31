vim9script

# aVim: comments on lines of files, for the agent, and the dialog to type one
#
# Maintainer:	Luiz Parente
# Last Change:	2026 Dec 31
#
# A modal dialog in the middle of the screen with a drop shadow:
#
#   Comment on src/main.c:12
#   return foo(bar);
#
#   <text area>
#
#   2 more comments in 2 files
#   Save comment   Save and send to agent   Clear comment   Cancel
#
# "Clear comment" is only there when the line has a comment already.
#
# The comments are kept for each file, also when it is not shown or its tab is
# closed, until they are sent or cleared.  They are not written anywhere.
#
# This only asks and remembers.  The answer goes to avim#CommentAnswer(), which
# also gives the comments to the agent.  See ":help avim-comments".

# The files with comments, in the order they got the first one: "path" is the
# full name, "lines" the text of the file when "items" was last brought up to
# date, and each of the "items" has "lnum", "text" and "removed", the lines of
# the last commit that are gone from just above (or below) that line.  An item
# without text is the one that is being typed.
var files: list<dict<any>> = []
# The file and the item that the dialog is about.
var file: dict<any> = {}
var item: dict<any> = {}

# The comments {{{1

def Path(nr: number): string
  return bufname(nr) == '' ? '' : fnamemodify(bufname(nr), ':p')
enddef

def Find(path: string): dict<any>
  for f in files
    if f.path == path
      return f
    endif
  endfor
  return {}
enddef

# The items that have a comment.
def Saved(f: dict<any>): list<dict<any>>
  return empty(f) ? [] : filter(copy(f.items), (_, i) => i.text != '')
enddef

# Forget the files that have no comments.
def Purge()
  for f in files
    f.items = Saved(f)
  endfor
  filter(files, (_, f) => !empty(f.items))
enddef

# How many comments there are, and in how many files.  Not counting "skip".
def Count(skip: dict<any> = {}): list<number>
  var total = 0
  var used = 0
  for f in files
    var n = len(filter(Saved(f), (_, i) => i isnot skip))
    total += n
    used += n > 0 ? 1 : 0
  endfor
  return [total, used]
enddef

export def Total(): number
  return Count()[0]
enddef

# What the dialogs for quitting say about "n" comments, in lines that fit there.
export def LostText(n: number): list<string>
  return n == 1
        ? ['1 review comment for the agent', 'is not sent and will be lost.']
        : [n .. ' review comments for the agent', 'are not sent and will be lost.']
enddef

# Where line "lnum" of the text "old" is in the text "new".
def NewLnum(lnum: number, old: list<string>, new: list<string>,
    hunks: list<dict<number>>): number
  var shift = 0
  for h in hunks
    var offset = lnum - 1 - h.from_idx
    if offset < 0
      break
    endif
    if offset >= h.from_count
      shift += h.to_count - h.from_count
      continue
    endif
    # In the part that changed: the nearest line with the same text there, or
    # the one that is as far down.
    var best = min([offset, max([0, h.to_count - 1])])
    var dist = -1
    for i in range(h.to_count)
      if new[h.to_idx + i] ==# old[lnum - 1]
            && (dist < 0 || abs(i - offset) < dist)
        best = i
        dist = abs(i - offset)
      endif
    endfor
    return max([1, min([h.to_idx + best + 1, len(new)])])
  endfor
  return max([1, min([lnum + shift, len(new)])])
enddef

# The text of buffer "nr" may be different from when this was last called, by
# typing, or because the agent wrote the file.  Move the comments along with
# their lines and color these.
export def Show(nr: number)
  if !bufloaded(nr)
    return
  endif
  var f = empty(files) ? {} : Find(Path(nr))
  sign_unplace('avim_comment', {buffer: nr})
  if empty(f)
    return
  endif
  var lines = getbufline(nr, 1, '$')
  if lines != f.lines
    var hunks = diff(f.lines, lines, {output: 'indices'})
    for i in f.items
      i.lnum = NewLnum(i.lnum, f.lines, lines, hunks)
    endfor
    f.lines = lines
  endif
  # Over the green of an added line.
  sign_define('AvimComment', {linehl: 'AvimDiffComment'})
  sign_placelist(mapnew(Saved(f), (_, i) => ({
    group: 'avim_comment', name: 'AvimComment', buffer: nr, lnum: i.lnum,
    priority: 20})))
enddef

def ShowAll()
  for info in getbufinfo({bufloaded: 1})
    Show(info.bufnr)
  endfor
enddef

# File or directory "old" is now called "new".
export def Rename(old: string, new: string)
  for f in copy(files)
    var path = avim#rename#Moved(f.path, old, new)
    if path != ''
      # What was there was replaced.
      filter(files, (_, other) => other is f || other.path != path)
      f.path = path
    endif
  endfor
enddef

# File or directory "path" was deleted.  When that failed, what is still there
# keeps its comments.
export def Forget(path: string)
  filter(files, (_, f) => avim#rename#Moved(f.path, path, path) == ''
    || getftype(f.path) != '')
enddef

# All the comments were sent.
export def Clear()
  files = []
  ShowAll()
enddef

# A line of code as it is quoted: without control characters, these would be
# keys for the agent.
def Quote(line: string): string
  var text = substitute(line, '\t', '    ', 'g')
  text = substitute(text, '[[:cntrl:]]', ' ', 'g')
  return strcharpart(substitute(text, '\s\+$', '', ''), 0, 200)
enddef

# The path of "path" for the agent, which runs in directory "dir".
def Relative(path: string, dir: string): string
  return stridx(path, dir .. '/') == 0 || stridx(path, dir .. '\') == 0
        ? strpart(path, strlen(dir) + 1) : path
enddef

# How many of the lines that were removed are quoted.
const MAX_REMOVED = 10

# What the agent is told: all the comments, of all the files.
export def Prompt(dir: string): string
  ShowAll()
  var out: list<string> = []
  for f in files
    for i in sort(Saved(f), (a, b) => a.lnum - b.lnum)
      out += ['', $'{Relative(f.path, dir)}:{i.lnum}']
      for line in i.removed[: MAX_REMOVED - 1]
        out->add('> - ' .. Quote(line))
      endfor
      if len(i.removed) > MAX_REMOVED
        out->add($'> - ... ({len(i.removed) - MAX_REMOVED} more removed lines)')
      endif
      out->add('> ' .. Quote(get(f.lines, i.lnum - 1, '')))
      out += split(i.text, "\n", true)
    endfor
  endfor
  return empty(out) ? '' : join([Total() == 1
        ? 'Please address this review comment:'
        : 'Please address these review comments:'] + out, "\n")
enddef

# The dialog {{{1

const GAP = '  '
const PROP_TYPES = ['AvimDlgTitle', 'AvimDlgDim', 'AvimDlgBtn',
  'AvimDlgBtnFocus', 'AvimDlgErr', 'AvimDlgInput']

var dialog = 0
var shadow = 0
var title = ''
# The label of each button and the answer it gives, '' for nothing.
var buttons: list<list<string>> = []
# 0 for the text area, then one for each button.
var focus = 0
# The text, the cursor in it (the column is a character index) and the first
# row that is shown.
var msg: list<string> = ['']
var mrow = 0
var mcol = 0
var top = 0
var error = ''
# Between the keys that start and end a bracketed paste.
var pasting = false
# The width of the text, the rows of the text area and the buttons on each row.
var cw = 0
var ht = 0
var button_rows: list<list<number>> = []
var saved_t_ve = ''
var cursor_hidden = false

def HideCursor()
  if !cursor_hidden
    saved_t_ve = &t_ve
    &t_ve = ''
    cursor_hidden = true
  endif
enddef

def ShowCursor()
  if cursor_hidden
    &t_ve = saved_t_ve
    cursor_hidden = false
    avim#SyncCursor()
  endif
enddef

export def IsOpen(): bool
  return dialog != 0 && !empty(popup_getpos(dialog))
enddef

export def Popup(): number
  return dialog
enddef

# Close the dialog without an answer.
export def Close()
  if dialog != 0
    popup_close(dialog)
  endif
enddef

# Forget everything, for the tests.
export def Reset()
  Close()
  Clear()
enddef

# Also called when something else closed the popup.
def OnClose(id: number, _result: any)
  dialog = 0
  if shadow != 0
    popup_close(shadow)
    shadow = 0
  endif
  autocmd! avim_comment
  ShowCursor()
enddef

# The text without white space at the end of the lines and empty lines around
# it.
def Message(): string
  var text = join(mapnew(msg, (_, l) => substitute(l, '\s\+$', '', '')), "\n")
  return substitute(text, '^\n\+\|\n\+$', '', 'g')
enddef

def Answer(what: string)
  var text = Message()
  if what == 'save' || what == 'send'
    # Without a new comment the ones that are there can still be sent.
    if text == '' && (what == 'save' || item.text != '' || Total() == 0)
      error = item.text == '' ? 'Type a comment.'
            : 'Type a comment, or use "Clear comment".'
      focus = 0
      return
    endif
    item.text = text
  elseif what == 'clear'
    item.text = ''
  endif
  Close()
  Purge()
  if what != ''
    # After the filter returned.
    feedkeys($"\<Cmd>call avim#CommentAnswer('{what}')\<CR>", 'in')
  endif
enddef

# Split a line of the text in rows that fit, after a space when there is one:
# [first character, number of characters] for each.  There is always room for
# the cursor after the text.
def Wrap(line: string): list<list<number>>
  var rows: list<list<number>> = []
  var rest = line
  var from = 0
  while true
    var part = strcharpart(rest, 0, cw - 1)
    while strdisplaywidth(part) > cw - 1
      part = strcharpart(part, 0, strchars(part) - 1)
    endwhile
    if part ==# rest
      return add(rows, [from, strchars(rest)])
    endif
    var space = strridx(part, ' ')
    if space > 0
      part = strpart(part, 0, space + 1)
    endif
    var n = max([1, strchars(part)])
    add(rows, [from, n])
    rest = strcharpart(rest, n)
    from += n
  endwhile
  return rows
enddef

# All the rows of the text: [line, first character, number of characters].
def Rows(): list<list<number>>
  var rows: list<list<number>> = []
  for i in range(len(msg))
    rows += mapnew(Wrap(msg[i]), (_, r) => [i] + r)
  endfor
  return rows
enddef

# The row in "rows" with the cursor.
def CursorRow(rows: list<list<number>>): number
  var found = 0
  for i in range(len(rows))
    if rows[i][0] == mrow && rows[i][1] <= mcol
      found = i
    endif
  endfor
  return found
enddef

# Up or down, by rows of the screen.
def MoveRow(step: number)
  var rows = Rows()
  var cur = CursorRow(rows)
  var to = cur + step
  if to < 0 || to >= len(rows)
    return
  endif
  var cells = strdisplaywidth(strcharpart(msg[mrow], rows[cur][1], mcol - rows[cur][1]))
  var [line, from, count] = rows[to]
  # In a row that goes on in the next one the last place is on its last
  # character.
  var last = to + 1 < len(rows) && rows[to + 1][0] == line ? count - 1 : count
  var n = 0
  while n < last && strdisplaywidth(strcharpart(msg[line], from, n + 1)) <= cells
    n += 1
  endwhile
  mrow = line
  mcol = from + n
enddef

def Type(text: string)
  msg[mrow] = strcharpart(msg[mrow], 0, mcol) .. text .. strcharpart(msg[mrow], mcol)
  mcol += strchars(text)
enddef

def TextKey(key: string)
  var line = msg[mrow]
  var before = strcharpart(line, 0, mcol)
  var after = strcharpart(line, mcol)
  var c = char2nr(key)
  if key == "\<CR>" || key == "\<NL>" || key == "\<S-CR>"
    msg[mrow] = before
    insert(msg, after, mrow + 1)
    mrow += 1
    mcol = 0
  elseif key == "\<Tab>"
    # Only from pasted text.
    Type('    ')
  elseif key == "\<BS>" || key == "\<C-H>" || key == "\x7f"
    if mcol > 0
      msg[mrow] = strcharpart(before, 0, mcol - 1) .. after
      mcol -= 1
    elseif mrow > 0
      mcol = strchars(msg[mrow - 1])
      msg[mrow - 1] ..= line
      remove(msg, mrow)
      mrow -= 1
    endif
  elseif key == "\<Del>"
    if after != ''
      msg[mrow] = before .. strcharpart(after, 1)
    elseif mrow < len(msg) - 1
      msg[mrow] ..= msg[mrow + 1]
      remove(msg, mrow + 1)
    endif
  elseif key == "\<Left>"
    if mcol > 0
      mcol -= 1
    elseif mrow > 0
      mrow -= 1
      mcol = strchars(msg[mrow])
    endif
  elseif key == "\<Right>"
    if after != ''
      mcol += 1
    elseif mrow < len(msg) - 1
      mrow += 1
      mcol = 0
    endif
  elseif key == "\<Up>"
    MoveRow(-1)
  elseif key == "\<Down>"
    MoveRow(1)
  elseif key == "\<Home>" || key == "\<C-A>"
    mcol = 0
  elseif key == "\<End>" || key == "\<C-E>"
    mcol = strchars(line)
  elseif key == "\<C-U>"
    msg[mrow] = after
    mcol = 0
  elseif key == "\<C-K>"
    msg[mrow] = before
  elseif key == "\<C-W>"
    var kept = substitute(substitute(before, '\s\+$', '', ''), '\S\+$', '', '')
    msg[mrow] = kept .. after
    mcol = strchars(kept)
  elseif c >= 32 && c != 127 && (c < 128 || c >= 160)
    # Text.  Keys that start with the byte 0x80 are special keys.
    Type(substitute(key, '[[:cntrl:]]', '', 'g'))
  else
    return
  endif
  error = ''
enddef

def Filter(id: number, key: string): bool
  if key == "\<PasteStart>"
    pasting = true
    return true
  elseif key == "\<PasteEnd>"
    pasting = false
  elseif pasting
    if focus == 0
      TextKey(key)
    endif
    # Drawn when all of it is there.
    return true
  elseif key == "\<Esc>" || key == "\<C-C>"
    Answer('')
    return true
  elseif key == "\<Tab>"
    focus = (focus + 1) % (len(buttons) + 1)
  elseif key == "\<S-Tab>"
    focus = (focus + len(buttons)) % (len(buttons) + 1)
  elseif focus == 0
    TextKey(key)
  elseif key == "\<Right>"
    focus = focus % len(buttons) + 1
  elseif key == "\<Left>"
    focus = (focus + len(buttons) - 2) % len(buttons) + 1
  elseif key == "\<Up>"
    focus = 0
  elseif key == "\<CR>" || key == "\<NL>" || key == ' '
    Answer(buttons[focus - 1][1])
  endif
  Render()
  return true
enddef

def Text(text: string, type: string): dict<any>
  return {text: text, props: text == '' ? []
        : [{col: 1, length: strlen(text), type: type}]}
enddef

# Shorten "text" to fit, keeping the start or the end.
def Clip(text: string, w: number, keep_end = false): string
  var s = text
  while strdisplaywidth(s) > w - (s ==# text ? 0 : 3) && s != ''
    s = keep_end ? strcharpart(s, 1) : strcharpart(s, 0, strchars(s) - 1)
  endwhile
  return s ==# text ? s : keep_end ? '...' .. s : s .. '...'
enddef

def InputRow(row: list<number>, has_cursor: bool): dict<any>
  var line = empty(row) ? '' : strcharpart(msg[row[0]], row[1], row[2])
  line ..= repeat(' ', cw - strdisplaywidth(line))
  var d = Text(line, 'AvimDlgInput')
  if has_cursor
    var at = mcol - row[1]
    add(d.props, {col: byteidx(line, at) + 1,
          length: strlen(strcharpart(line, at, 1)), type: 'AvimDlgCursor'})
  endif
  return d
enddef

def ButtonRow(row: list<number>): dict<any>
  var used = strlen(join(mapnew(row, (_, b) => buttons[b][0]), GAP))
  var line = repeat(' ', max([0, (cw - used) / 2]))
  var props: list<dict<any>> = []
  for b in row
    add(props, {col: strlen(line) + 1, length: strlen(buttons[b][0]),
          type: focus == b + 1 ? 'AvimDlgBtnFocus' : 'AvimDlgBtn'})
    line ..= buttons[b][0] .. GAP
  endfor
  return {text: line, props: props}
enddef

def Render()
  if !IsOpen()
    return
  endif
  var rows = Rows()
  var cur = CursorRow(rows)
  top = max([0, cur - ht + 1, min([top, cur, len(rows) - ht])])
  var [others, used] = Count(item)
  var status = others == 0 ? ''
        : (others == 1 ? '1 more comment' : others .. ' more comments')
        .. (used == 1 ? ' in 1 file' : $' in {used} files')
  var text = [
    Text('Comment on ' .. Clip($'{title}:{item.lnum}', cw - 11, true), 'AvimDlgTitle'),
    Text(Clip(trim(Quote(get(file.lines, item.lnum - 1, ''))), cw), 'AvimDlgDim'),
    Text('', ''),
  ]
  for i in range(top, top + ht - 1)
    add(text, InputRow(get(rows, i, []), focus == 0 && i == cur))
  endfor
  text += [error != '' ? Text(error, 'AvimDlgErr') : Text(status, 'AvimDlgDim')]
        + mapnew(button_rows, (_, r) => ButtonRow(r))
  popup_settext(dialog, text)
enddef

# Work out the size and put the dialog in the middle of the screen, the shadow
# one line and two columns off.
def Place()
  cw = max([28, min([&columns - 12, 72])])
  # As many buttons on a row as fit.
  button_rows = [[]]
  var used = 0
  for b in range(len(buttons))
    var w = strlen(buttons[b][0])
    if used > 0 && used + strlen(GAP) + w > cw
      add(button_rows, [])
      used = 0
    endif
    add(button_rows[-1], b)
    used += w + (used > 0 ? strlen(GAP) : 0)
  endfor
  # Around the text area: the title, the code, a blank, the status, the buttons
  # and the border.
  var chrome = 6 + len(button_rows)
  ht = max([2, min([8, &lines - chrome - 4])])
  var line = max([1, (&lines - chrome - ht) / 2 + 1])
  var col = max([1, (&columns - cw - 4) / 2 + 1])
  popup_setoptions(dialog, {line: line, col: col, minwidth: cw, maxwidth: cw,
    minheight: ht + chrome - 2, maxheight: ht + chrome - 2})
  popup_setoptions(shadow, {line: line + 1, col: col + 2, minwidth: cw + 4,
    maxwidth: cw + 4, minheight: ht + chrome, maxheight: ht + chrome})
  Render()
enddef

def SetupHighlight()
  highlight default AvimDlgShadow ctermfg=NONE ctermbg=232 guifg=NONE guibg=#050505
  highlight default AvimDlgDim ctermfg=244 guifg=#7f848e
  highlight default AvimDlgErr ctermfg=204 guifg=#e06c75 cterm=bold gui=bold
  highlight default AvimDlgInput ctermbg=238 guibg=#2c313a
  avim#colors#DefineDialog()
  for type in PROP_TYPES
    if empty(prop_type_get(type))
      prop_type_add(type, {highlight: type})
    endif
  endfor
  # Over the box it is typed in.
  if empty(prop_type_get('AvimDlgCursor'))
    prop_type_add('AvimDlgCursor', {highlight: 'AvimDlgCursor', priority: 100})
  endif
enddef

# Border characters.  The source stays ASCII so this file still compiles
# when 'encoding' is not utf-8.
def BorderChars(): list<string>
  if &encoding == 'utf-8'
    return [nr2char(0x2500), nr2char(0x2502), nr2char(0x2500), nr2char(0x2502),
          nr2char(0x256d), nr2char(0x256e), nr2char(0x256f), nr2char(0x2570)]
  endif
  return ['-', '|', '-', '|', '+', '+', '+', '+']
enddef

# Ask for the comment on line "lnum" of buffer "nr", or change the one it has.
# "removed" has the lines of the last commit that are gone there and "dir" is
# where the agent runs.  Return FALSE when the screen is too small for the
# dialog.
export def Open(nr: number, lnum: number, removed: list<string>, dir: string): bool
  if IsOpen()
    return true
  endif
  if &columns < 40 || &lines < 16
    return false
  endif
  Purge()
  Show(nr)
  file = Find(Path(nr))
  if empty(file)
    file = {path: Path(nr), lines: getbufline(nr, 1, '$'), items: []}
    add(files, file)
  endif
  var there = filter(copy(file.items), (_, i) => i.lnum == lnum)
  if empty(there)
    item = {lnum: lnum, text: '', removed: removed}
    add(file.items, item)
  else
    item = there[0]
  endif

  buttons = [[' Save comment ', 'save'], [' Save and send to agent ', 'send']]
        + (item.text == '' ? [] : [[' Clear comment ', 'clear']])
        + [[' Cancel ', '']]
  title = Relative(file.path, dir)
  msg = split(item.text, "\n", true) ?? ['']
  mrow = len(msg) - 1
  mcol = strchars(msg[mrow])
  top = 0
  focus = 0
  error = ''
  pasting = false

  SetupHighlight()
  HideCursor()
  dialog = popup_create([''], {
    zindex: 300,
    pos: 'topleft',
    line: 1,
    col: 1,
    wrap: false,
    padding: [0, 1, 0, 1],
    border: [1, 1, 1, 1],
    borderchars: BorderChars(),
    borderhighlight: ['AvimDlgBorder'],
    highlight: 'AvimDlgNormal',
    modal: true,
    mapping: false,
    drag: false,
    filter: Filter,
    callback: OnClose,
  })
  if dialog == 0
    ShowCursor()
    return false
  endif
  shadow = popup_create([''], {
    zindex: 299,
    pos: 'topleft',
    line: 1,
    col: 1,
    highlight: 'AvimDlgShadow',
    wrap: false,
    focusable: false,
  })
  augroup avim_comment
    autocmd!
    autocmd VimResized * Place()
  augroup END
  Place()
  return true
enddef

# vim: sw=2 sts=2 et
