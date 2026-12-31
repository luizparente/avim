vim9script

# aVim: the Commit Dialog
#
# Maintainer:	Luiz Parente
# Last Change:	2026 Dec 21
#
# A modal dialog in the middle of the screen with a drop shadow:
#
#   Committing to branch main.
#
#   Files  (2 of 2 selected)
#   [x] M a.txt                       +2 -1
#   [x] ? new.txt
#
#   Commit message
#   <text area>
#
#   [ ] Commit and push
#
#        Commit
#
# The dialog is a popup window with a filter, that does all the key handling,
# also for the text area.  All files start selected.  What is selected is
# staged and committed when the button is pressed, nothing else is touched: a
# file that is not selected keeps whatever state it has in the index.  Until
# then nothing is changed in the repository.  The check box starts off.  When
# it is on, the button says "Commit and push" and a push follows the commit.
#
# The commit does not block the editor.  "git add" is a job.  "git commit" and
# "git push" run in a hidden terminal, so that hooks and the gpg program have a
# terminal to ask a question on.  The dialog shows a spinner, and the screen of
# that terminal as soon as there is any output, and sends the keys that are
# typed to it.  When the commit or the push fails, another dialog opens over
# this one with the output, and that pane scrolls.
#
# See ":help avim-commit".

# Text property types, and their highlight groups.
const PROP_TYPES = [
  'AvimDlgTitle', 'AvimDlgLabel', 'AvimDlgLabelFocus', 'AvimDlgBox',
  'AvimDlgDim', 'AvimDlgErr', 'AvimDlgInput', 'AvimDlgBtn', 'AvimDlgBtnFocus',
]
# Text property types that are drawn over the others.
const TOP_TYPES = ['AvimDlgSel', 'AvimDlgSelNC', 'AvimDlgCursor']

# The popup windows: the dialog and the shadow behind it.  Zero when closed.
var dialog = 0
var shadow = 0

# The files in the dialog: "path", "letter", "counts" like in the Diff
# Explorer, and "sel": whether it is in the commit.
var files: list<dict<any>> = []
var branch = ''
var root = ''
# What has the focus: 0 files, 1 message, 2 the push check box, 3 the button.
var focus = 0
# The cursor in the files, and the first file that is shown.
var fcur = 0
var ftop = 0
# The text of the message, the cursor in it (the column is a character
# index), and the first line that is shown.
var msg: list<string> = ['']
var mrow = 0
var mcol = 0
var mtop = 0
# The commit that is being made.  "phase" is "form" (the dialog as it is
# typed in) or "busy" (git is running).  "run_id" tells the callbacks of an
# old run that they are not needed anymore.  "run_step" is "commit" during
# "git add" and "git commit", and "push" during "git push".
var phase = 'form'
var run_step = ''
var run_id = 0
var run_job: any = null
var run_buf = 0
var run_tmp: list<string> = []
var run_rows = 0
var run_seen = false
var run_settled = false
var run_cancels = 0
var run_start = reltime()
var run_timer = 0
var run_spin = 0
var run_lines: list<string> = []
var run_status = 0
# A line below the message: an error or information.
var status = ''
var status_error = false
# The message of a dialog that was closed without committing.
var draft: list<string> = []
# The size of the parts of the dialog: width of the text, rows of the list of
# files and of the message.
var cw = 0
var hf = 0
var ht = 0
var was_terminal = false
# The "cursor visible" sequence, kept while the dialog is open.  The message
# draws its own caret.  The terminal cursor would otherwise sit on top of the
# popup, on whichever cell the window behind it was using.
var saved_t_ve = ''
var cursor_hidden = false
# Whether the button also pushes.  Off every time the dialog opens.
var also_push = false
# The push arguments, without the leading "git", chosen before anything runs.
var run_push: list<string> = []
# The error dialog over the commit dialog, and the lines of git output it
# shows.  "error_kind" is "commit" or "push".
var error_popup = 0
var error_shadow = 0
var error_kind = ''
var error_lines: list<string> = []
# The first line last set from here.  When a wheel arrives and the popup is
# already on another line, something else scrolled it (the Windows GUI and
# the Windows console do that for a popup under the pointer) and it must not
# be scrolled again.
var error_top = 1

# Hide the terminal cursor.  The next redraw sends the "cursor invisible"
# sequence and then an empty "cursor visible" sequence, so the cursor stays
# away.  Terminals on Linux, macOS and Windows use this sequence.
def HideCursor()
  if cursor_hidden
    return
  endif
  saved_t_ve = &t_ve
  &t_ve = ''
  cursor_hidden = true
enddef

# Put the terminal cursor sequence back.  The caller redraws.  Doing it here
# would paint the cursor onto the popup for one frame.
def ShowCursor()
  if !cursor_hidden
    return
  endif
  &t_ve = saved_t_ve
  cursor_hidden = false
  # Standard Mode hides the cursor again after the dialog puts the sequence
  # back.  Input Mode and the command line keep it.
  if exists('*avim#SyncCursor')
    avim#SyncCursor()
  endif
enddef

# Open the dialog.
export def Open()
  if dialog != 0 && !empty(popup_getpos(dialog))
    return
  endif
  # A dialog that was closed from outside, with a commit that was running.
  StopRun()
  dialog = 0
  shadow = 0
  # That close did not come through Close(), so the cursor may still be hidden.
  if cursor_hidden
    ShowCursor()
    redraw
  endif
  var lines = &lines
  if &columns < 40 || lines < 18
    echohl ErrorMsg
    echomsg 'aVim: the window is too small for the commit dialog'
    echohl None
    return
  endif
  if !Fetch()
    return
  endif
  SetupHighlight()
  focus = 0
  fcur = 0
  ftop = 0
  msg = empty(draft) ? [''] : copy(draft)
  mrow = len(msg) - 1
  mcol = strchars(msg[mrow])
  mtop = 0
  status = ''
  phase = 'form'
  also_push = false
  was_terminal = mode() == 't'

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
  Render()
  augroup avim_commit
    autocmd!
    autocmd VimResized * Resize()
  augroup END
enddef

# Close the dialog.  What was typed is kept for the next time, unless it was
# committed.
export def Close(committed: bool = false)
  # Drop the error dialog first, and do not treat that as the user dismissing
  # a failed push: this close is the commit dialog going away.
  DismissError()
  if dialog == 0
    if cursor_hidden
      ShowCursor()
      redraw
    endif
    return
  endif
  draft = committed ? [] : (Message() == '' ? [] : copy(msg))
  StopRun()
  # Restore the sequence first.  The redraw that removes the popup then shows
  # the cursor, in the window behind the dialog.
  ShowCursor()
  popup_close(dialog)
  popup_close(shadow)
  dialog = 0
  shadow = 0
  augroup avim_commit
    autocmd!
  augroup END
  if was_terminal && mode() != 't'
    # The dialog was opened from a job that is running in a terminal window.
    if &buftype == 'terminal'
      feedkeys('i', 'n')
    endif
  endif
  was_terminal = false
enddef

# Whether the dialog is open.
export def IsOpen(): bool
  return dialog != 0 && !empty(popup_getpos(dialog))
enddef

# The window IDs of the dialog and its shadow, zero when it is closed.
export def Popup(): number
  return dialog
enddef

export def Shadow(): number
  return shadow
enddef

# The window ID of the error dialog, zero when it is closed.
export def ErrorPopup(): number
  return error_popup
enddef

export def ErrorShadow(): number
  return error_shadow
enddef

# Forget everything, for the tests.
export def Reset()
  DismissError()
  StopRun()
  ShowCursor()
  popup_clear(true)
  dialog = 0
  shadow = 0
  error_popup = 0
  error_shadow = 0
  error_kind = ''
  error_lines = []
  error_top = 1
  also_push = false
  draft = []
  files = []
  augroup avim_commit
    autocmd!
  augroup END
enddef

# Data {{{1

# Run git in the repository and return {ok, out}: whether it worked and the
# lines it wrote.
def Git(args: list<string>): dict<any>
  var out: any = systemlist(['git', '--no-optional-locks', '--literal-pathspecs',
        '-c', 'core.quotepath=false'] + (root == '' ? [] : ['-C', root]) + args)
  # Without output the result is an empty String, not an empty List.
  if type(out) != v:t_list
    out = []
  endif
  return {ok: v:shell_error == 0, out: out}
enddef

# Get the files that are changed and the branch.  Return FALSE and give a
# message when there is nothing to commit.
def Fetch(): bool
  root = ''
  var top = Git(['rev-parse', '--show-toplevel'])
  if !top.ok || empty(top.out)
    echohl ErrorMsg
    echomsg 'aVim: not a git repository'
    echohl None
    return false
  endif
  root = top.out[0]
  var st = Git(['status', '--porcelain=v1', '--branch',
        '--untracked-files=all', '--no-renames'])
  if !st.ok
    echohl ErrorMsg
    echomsg 'aVim: git status failed'
    echohl None
    return false
  endif
  # Fails when there are no commits yet, then there are no counts.
  var diff = Git(['diff', 'HEAD', '--numstat', '--no-renames'])
  var data = avim#ParseGit(st.out, diff.ok ? diff.out : [])
  branch = data.branch
  files = []
  for f in data.tracked + data.untracked
    add(files, {path: f.path, letter: f.letter, counts: f.counts, sel: true})
  endfor
  sort(files, (a, b) => a.path < b.path ? -1 : a.path > b.path ? 1 : 0)
  if empty(files)
    echomsg 'aVim: nothing to commit'
    return false
  endif
  return true
enddef

# Layout {{{1

# Rows that are not the file list or the message: the title, a blank, the
# files label, a blank, the message label, the push check box, the status and
# the button.
const CHROME = 8

def DialogRows(): number
  return hf + ht + CHROME
enddef

# Work out the size of the parts of the dialog.
def Measure()
  cw = max([min([&columns - 12, 86]), 28])
  var room = &lines - 12
  ht = room >= 11 ? 5 : 3
  hf = min([14, max([len(files), 3]), max([room - ht, 2])])
enddef

# Put the dialog in the middle of the screen, the shadow one column and one
# line off.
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
  MoveError()
enddef

def SetupHighlight()
  highlight default AvimDlgNormal ctermfg=252 ctermbg=235 guifg=#abb2bf guibg=#1e2127
  highlight default AvimDlgShadow ctermfg=NONE ctermbg=232 guifg=NONE guibg=#050505
  highlight default AvimDlgLabel ctermfg=250 guifg=#abb2bf cterm=bold gui=bold
  highlight default AvimDlgDim ctermfg=244 guifg=#7f848e
  highlight default AvimDlgErr ctermfg=204 guifg=#e06c75 cterm=bold gui=bold
  highlight default AvimDlgInput ctermbg=238 guibg=#2c313a
  avim#colors#DefineDialog()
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
  # The colors of the status letters are the ones of the Diff Explorer.
  for type in ['AvimAdd', 'AvimDel', 'AvimMod', 'AvimNew', 'AvimOther']
    if empty(prop_type_get(type)) && hlexists(type)
      prop_type_add(type, {highlight: type})
    endif
  endfor
enddef

# Drawing {{{1

# Make a line of text with text properties from [text, property type] pairs.
# "overlay" is a text property type for the whole line.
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
  if strdisplaywidth(text) <= w
    return text
  endif
  var s = text
  while strdisplaywidth(s) > w - 1 && s != ''
    s = strcharpart(s, 1)
  endwhile
  return (&encoding == 'utf-8' ? '…' : '<') .. s
enddef

# Like Clip(), but keep the start: for a sentence.
def ClipEnd(text: string, w: number): string
  if strdisplaywidth(text) <= w
    return text
  endif
  var s = text
  while strdisplaywidth(s) > w - 1 && s != ''
    s = strcharpart(s, 0, strcharlen(s) - 1)
  endwhile
  return s .. (&encoding == 'utf-8' ? '…' : '>')
enddef

def LetterType(letter: string): string
  return letter == 'M' ? 'AvimMod' : letter == 'A' ? 'AvimAdd'
        : letter == 'D' ? 'AvimDel' : letter == '?' ? 'AvimNew' : 'AvimOther'
enddef

def FileRow(idx: number): dict<any>
  var f = files[idx]
  var scroll = len(files) > hf
  var sb_w = scroll ? 1 : 0
  var counts: list<list<string>> = []
  if !empty(f.counts)
    if f.counts[0] == '-'
      counts = [['bin', 'AvimDlgDim']]
    else
      counts = [['+' .. f.counts[0], 'AvimAdd'], [' ', ''],
            ['-' .. f.counts[1], 'AvimDel']]
    endif
  endif
  var counts_w = empty(counts) ? 0 : Width(counts) + 1
  var path_w = max([cw - 6 - counts_w - sb_w - 1, 4])
  var segs: list<list<string>> = [
    [f.sel ? '[x]' : '[ ]', 'AvimDlgBox'], [' ', ''],
    [f.letter, LetterType(f.letter)], [' ', ''],
    [PadTo(Clip(f.path, path_w), path_w), ''],
  ]
  if !empty(counts)
    extend(segs, [[' ', '']] + counts)
  endif
  var pad = cw - sb_w - Width(segs)
  if pad > 0
    add(segs, [repeat(' ', pad), ''])
  endif
  if scroll
    var n = len(files)
    var thumb = max([1, hf * hf / n])
    var pos = n > hf ? ftop * (hf - thumb) / (n - hf) : 0
    var row = idx - ftop
    var utf8 = &encoding == 'utf-8'
    var on = row >= pos && row < pos + thumb
    add(segs, [on ? (utf8 ? '█' : '#') : (utf8 ? '░' : '|'), 'AvimDlgDim'])
  endif
  var overlay = ''
  if idx == fcur
    overlay = focus == 0 ? 'AvimDlgSel' : 'AvimDlgSelNC'
  endif
  return Build(segs, overlay)
enddef

def Label(text: string, focused: bool, extra: string = ''): dict<any>
  return Build([[text, focused ? 'AvimDlgLabelFocus' : 'AvimDlgLabel'],
        [extra, 'AvimDlgDim']])
enddef

# The first column of the text that is shown, so that the cursor is in view.
def HScroll(): number
  return max([0, mcol - (cw - 2)])
enddef

def MsgRow(r: number): dict<any>
  var hoff = HScroll()
  # A row below the last line of the message is empty.
  var line = PadTo(r < 0 ? '' : strcharpart(msg[r], hoff, cw), cw)
  var d = Build([[line, '']], 'AvimDlgInput')
  if focus == 1 && r == mrow
    var cc = mcol - hoff
    add(d.props, {col: byteidx(line, cc) + 1,
          length: max([1, strlen(strcharpart(line, cc, 1))]),
          type: 'AvimDlgCursor'})
  endif
  return d
enddef

def Centered(segs: list<list<string>>, type: string): dict<any>
  var w = Width(segs)
  var lead = max([0, (cw - w) / 2])
  return Build([[repeat(' ', lead), '']] + segs)
enddef

export def Render()
  if !IsOpen()
    return
  endif
  if phase != 'form' && run_seen
    RenderRun()
    return
  endif
  var rows: list<dict<any>> = []
  var title = branch =~ 'no branch' || branch == ''
        ? 'Committing to a detached HEAD.'
        : 'Committing to branch ' .. Clip(branch, max([cw - 24, 8])) .. '.'
  add(rows, Build([[title, 'AvimDlgTitle']]))
  add(rows, Build([['', '']]))
  var nsel = len(filter(copy(files), (_, f) => f.sel))
  add(rows, Label('Files', focus == 0,
        '  (' .. nsel .. ' of ' .. len(files) .. ' selected)'))
  for i in range(hf)
    var idx = ftop + i
    add(rows, idx < len(files) ? FileRow(idx) : Build([['', '']]))
  endfor
  add(rows, Build([['', '']]))
  add(rows, Label('Commit message', focus == 1))
  for i in range(ht)
    add(rows, MsgRow(mtop + i < len(msg) ? mtop + i : -1))
  endfor
  add(rows, CheckRow())
  var shown = phase == 'busy' ? Progress() : status
  add(rows, shown == '' ? Build([['', '']])
        : Build([[Clip(shown, cw), status_error && phase == 'form' ? 'AvimDlgErr' : 'AvimDlgDim']]))
  var label = also_push ? ' Commit and push ' : ' Commit '
  add(rows, Centered([[label, focus == 3 ? 'AvimDlgBtnFocus' : 'AvimDlgBtn']], ''))
  popup_settext(dialog, rows)
enddef

# The "Commit and push" check box.  The whole line is lit when it has the
# focus, the same way a file row is.
def CheckRow(): dict<any>
  return Build([
    [also_push ? '[x]' : '[ ]', 'AvimDlgBox'], [' ', ''],
    ['Commit and push', 'AvimDlgLabel'],
  ], focus == 2 ? 'AvimDlgSel' : '')
enddef

# Keys {{{1

def KeepVisible()
  var n = len(files)
  fcur = max([0, min([fcur, n - 1])])
  if fcur < ftop
    ftop = fcur
  elseif fcur >= ftop + hf
    ftop = fcur - hf + 1
  endif
  ftop = max([0, min([ftop, n - hf])])
  mrow = max([0, min([mrow, len(msg) - 1])])
  if mrow < mtop
    mtop = mrow
  elseif mrow >= mtop + ht
    mtop = mrow - ht + 1
  endif
enddef

def Filter(id: number, key: string): bool
  # The error dialog is in front.  Its own filter takes the keys.  This is
  # only reached when that filter passed a key on, which it does not: a key
  # must not change the form while the error is open, and it must not reach
  # the window behind the dialog.
  if error_popup != 0
    return true
  endif
  if phase != 'form'
    RunKey(key)
    return true
  endif
  if key == "\<Esc>" || key == "\<C-C>"
    Close()
    return true
  endif
  if key == "\<Tab>"
    focus = (focus + 1) % 4
  elseif key == "\<S-Tab>"
    focus = (focus + 3) % 4
  elseif focus == 0
    FilesKey(key)
  elseif focus == 1
    MsgKey(key)
  elseif focus == 2
    if key == ' ' || key == "\<CR>" || key == "\<NL>" || key == 'x'
      also_push = !also_push
    endif
  elseif key == ' ' || key == "\<CR>" || key == "\<NL>"
    Commit()
  endif
  if dialog != 0
    KeepVisible()
    Render()
  endif
  return true
enddef

def FilesKey(key: string)
  var n = len(files)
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
  elseif key == ' ' || key == "\<CR>" || key == 'x'
    files[fcur].sel = !files[fcur].sel
  elseif key == 'a'
    # Select all, or when all are selected select none.
    var all = len(filter(copy(files), (_, f) => !f.sel)) == 0
    for f in files
      f.sel = !all
    endfor
  endif
enddef

def MsgKey(key: string)
  var line = msg[mrow]
  var before = strcharpart(line, 0, mcol)
  var after = strcharpart(line, mcol)
  var c = char2nr(key)
  if key == "\<CR>" || key == "\<NL>"
    msg[mrow] = before
    insert(msg, after, mrow + 1)
    mrow += 1
    mcol = 0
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
    if mrow > 0
      mrow -= 1
      mcol = min([mcol, strchars(msg[mrow])])
    endif
  elseif key == "\<Down>"
    if mrow < len(msg) - 1
      mrow += 1
      mcol = min([mcol, strchars(msg[mrow])])
    endif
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
    # Text.  Keys that start with the byte 0x80 are special keys.  Pasted text
    # can come as one key, a line break or another control character in it
    # would end up in the message.
    var text = substitute(key, '[[:cntrl:]]', '', 'g')
    msg[mrow] = before .. text .. after
    mcol += strchars(text)
  endif
enddef

# Commit {{{1

# The message without empty lines around it, or an empty string.
def Message(): string
  var lines = copy(msg)->map((_, l) => substitute(l, '\s\+$', '', ''))
  while !empty(lines) && lines[-1] == ''
    remove(lines, -1)
  endwhile
  while !empty(lines) && lines[0] == ''
    remove(lines, 0)
  endwhile
  return join(lines, "\n")
enddef

def Fail(text: string, to_focus: number = -1)
  status = text
  status_error = true
  if to_focus >= 0
    focus = to_focus
  endif
enddef

# Stage what is selected and commit it, without blocking: the work is done by
# jobs, and the dialog stays open until git is done.  What is not selected is
# not touched: "git commit -- {paths}" takes the files that are named, as they
# are in the working tree, and leaves the index of every other file as it was,
# also when it has staged changes.
def Commit()
  var chosen = mapnew(filter(copy(files), (_, f) => f.sel), (_, f) => f.path)
  var text = Message()
  if empty(chosen)
    Fail('Select at least one file.', 0)
    return
  endif
  if text == ''
    Fail('Write a commit message.', 1)
    return
  endif
  # git does not make a commit of some files only, in the middle of a merge or
  # of a cherry-pick: everything that is staged is committed.
  var whole = InSequence()
  if whole && len(chosen) != len(files)
    Fail('A merge or cherry-pick is not done: select all the files.', 0)
    return
  endif
  # Decide the push before anything is written, so a refusal does not leave a
  # commit behind.  The arguments are kept and used after the commit succeeds.
  run_push = []
  if also_push
    var plan = PushPlan()
    if !plan.ok
      Fail(plan.error, 2)
      return
    endif
    run_push = plan.args
  endif
  run_id += 1
  var id = run_id
  phase = 'busy'
  run_step = 'commit'
  run_seen = false
  run_settled = false
  run_cancels = 0
  run_start = reltime()
  run_spin = 0
  run_status = 0
  run_tmp = [tempname()]
  writefile(split(text, "\n", true), run_tmp[0])
  run_timer = timer_start(100, (_) => Tick(), {repeat: -1})
  var to_add = Addable(chosen)
  if empty(to_add)
    # Without a path "git add -A" stages everything.
    AfterAdd(chosen, whole, 0)
    return
  endif
  # Nothing reads from the terminal here, git does not ask anything for "add".
  # The errors go to a file, that is complete when "exit_cb" is called.
  var errfile = tempname()
  add(run_tmp, errfile)
  run_job = job_start(GitCommand(['add', '-A'] + PathArgs(to_add)), {
    in_io: 'null',
    out_io: 'null',
    err_io: 'file',
    err_name: errfile,
    exit_cb: (_, st) => {
      if id == run_id
        try
          AfterAdd(chosen, whole, st, errfile)
        catch
          EndRun(v:exception)
        endtry
      endif
    },
  })
  if job_status(run_job) == 'fail'
    EndRun('Cannot run git.')
  endif
enddef

# The files of {paths} that "git add" can take.  It fails, and stages nothing
# at all, when one of them is not in the working tree and not in the index
# either.  That is a file whose deletion is staged already (the old name after
# "git mv", or "git rm"), which needs no "add", or a new file that was deleted
# after the dialog was opened.
def Addable(paths: list<string>): list<string>
  var gone = filter(copy(paths), (_, p) => getftype(root .. '/' .. p) == '')
  if empty(gone)
    return paths
  endif
  # The files that are in the index only.
  var out = system(GitCommand(['ls-files', '--deleted', '-z']))
  if v:shell_error != 0
    return paths
  endif
  var skip = {}
  for p in gone
    skip[p] = true
  endfor
  # NUL characters in the output are made into SOH ones.
  for p in split(out, "\x01")
    if has_key(skip, p)
      remove(skip, p)
    endif
  endfor
  return filter(copy(paths), (_, p) => !has_key(skip, p))
enddef

def GitCommand(args: list<string>): list<string>
  return ['git', '--no-optional-locks', '--literal-pathspecs', '-c',
        'core.quotepath=false', '-C', root] + args
enddef

# Whether a merge or a cherry-pick is going on.
def InSequence(): bool
  for name in ['MERGE_HEAD', 'CHERRY_PICK_HEAD']
    var res = Git(['rev-parse', '--git-path', name])
    if res.ok && !empty(res.out)
      var path = res.out[0]
      # Relative to the top directory, as git was run there.
      if path !~ '^\([/\\]\|\a:\)'
        path = root .. '/' .. path
      endif
      if filereadable(path)
        return true
      endif
    endif
  endfor
  return false
enddef

# The files for a git command, after the "--".  A list that is long goes in a
# file, not on the command line, that has a length limit.  That file is
# deleted by StopRun().
def PathArgs(paths: list<string>): list<string>
  if strlen(join(paths, ' ')) < 8000
    return ['--'] + paths
  endif
  var file = tempname()
  var data = 0z
  for p in paths
    data += str2blob([p]) + 0z00
  endfor
  writefile(data, file)
  add(run_tmp, file)
  return ['--pathspec-from-file=' .. file, '--pathspec-file-nul']
enddef

# "git add" is done: commit what has a change that is staged now.  {errfile}
# has what it wrote to stderr.
def AfterAdd(chosen: list<string>, whole: bool, exit: number,
      errfile: string = '')
  if phase != 'busy'
    return
  endif
  if run_cancels > 0
    EndRun('Cancelled, nothing was committed.')
    return
  endif
  if exit != 0
    # Before EndRun(), that deletes the file.  Warnings can come first, and
    # advice after it: prefer the line with the error.
    var lines = filereadable(errfile)
          ? mapnew(readfile(errfile), (_, l) => CleanLine(l)) : []
    var errors = filter(copy(lines), (_, l) => l =~ '^\(fatal\|error\): ')
    var why = LastText(empty(errors) ? lines : errors, '')
    why = substitute(why, '^\(fatal\|error\): ', '', '')
    EndRun(ClipEnd('git add failed' .. (why == '' ? '' : ': ' .. why), cw))
    return
  endif
  var paths = chosen
  if !whole
    # A file that was added to the index and then deleted is gone after the
    # "add", and "git commit" fails on a path that git does not know.  Only
    # name the files that have a change that is staged now.  "-z" avoids the
    # quoting of names.
    var staged = system(GitCommand(['diff', '--cached', '--name-only',
          '--no-renames', '-z']))
    if v:shell_error != 0
      EndRun('git failed')
      return
    endif
    # NUL characters in the output are made into SOH ones.
    var changed = {}
    for name in split(staged, "\x01")
      changed[name] = true
    endfor
    paths = filter(copy(chosen), (_, p) => has_key(changed, p))
    if empty(paths)
      EndRun('Nothing to commit in the selected files.', 0)
      return
    endif
  endif
  if !StartTerm(['commit', '-q', '-F', run_tmp[0]] + (whole ? [] : PathArgs(paths)))
    EndRun('Cannot run git.')
  endif
enddef

# The terminal is finished when it is known what it showed.
def WaitFinished(id: number, tries: number)
  try
    Finished(id, tries)
  catch
    EndRun(v:exception)
  endtry
enddef

def Finished(id: number, tries: number)
  if id != run_id || phase != 'busy'
    return
  endif
  if run_buf != 0 && term_getstatus(run_buf) !~ 'finished' && tries < 40
    timer_start(50, (_) => WaitFinished(id, tries + 1))
    return
  endif
  if run_status == 0
    # Esc landed as the commit exited.  The commit is real, so do not say
    # that nothing was committed, and do not start the push.
    if run_cancels > 0 && also_push && run_step == 'commit'
      var n = SelectedCount()
      Close(true)
      avim#AfterGit()
      echomsg 'aVim: committed ' .. FilesWord(n) .. ', the push was cancelled.'
      return
    endif
    if run_step == 'commit' && also_push
      StartPush()
      return
    endif
    Succeeded()
    return
  endif
  # A cancel is settled by the exit status.  Do not wait to paint a log of a
  # run the user already stopped.
  if run_cancels > 0
    Cancelled()
    return
  endif
  # The job is done, but the terminal may not have taken in the last of its
  # output yet: give it a moment before the screen is read.
  if !run_settled
    run_settled = true
    timer_start(150, (_) => WaitFinished(id, tries))
    return
  endif
  ShowError()
enddef

# The lines of the screen of the terminal, without trailing white space.
def ScreenLines(): list<string>
  if run_buf == 0 || !bufexists(run_buf)
    return []
  endif
  var size = term_getsize(run_buf)
  var rows = 0
  if type(size) == v:t_list && !empty(size)
    rows = size[0]
  endif
  if rows < 1
    rows = run_rows
  endif
  return mapnew(range(1, rows), (_, n) => TermText(n))
enddef

def TermText(n: number): string
  var raw = term_getline(run_buf, n)
  if raw == null
    return ''
  endif
  return CleanLine(raw)
enddef

# Drop control characters and trailing blanks.  The terminal has already
# interpreted cursor motion, so what remains is the text the user should read.
def CleanLine(s: string): string
  # OSC (a title, a color) ends with BEL or with ST.
  var t = substitute(s, '\%x1b\][^\x07]*\%x07', '', 'g')
  t = substitute(t, '\%x1b\][^\x1b]*\%x1b\\', '', 'g')
  # CSI, which is what a terminal uses for color and cursor motion.
  t = substitute(t, '\%x1b\[[0-9:;<=>?]*[ -/]*[@-~]', '', 'g')
  # Any other escape and the character after it.
  t = substitute(t, '\%x1b.', '', 'g')
  t = substitute(t, '[\x00-\x08\x0b\x0c\x0e-\x1f]', '', 'g')
  return substitute(t, '\s\+$', '', '')
enddef

def TrimEnds(lines: list<string>): list<string>
  var out = copy(lines)
  while !empty(out) && out[0] =~ '^\s*$'
    remove(out, 0)
  endwhile
  while !empty(out) && out[-1] =~ '^\s*$'
    remove(out, -1)
  endwhile
  return out
enddef

# The scrollback is in the buffer once the job has finished.  The visible
# screen is copied there too; if that copy has not landed yet, append it.
def CollectOutput(): list<string>
  var lines: list<string> = []
  if run_buf != 0 && bufexists(run_buf)
    lines = mapnew(getbufline(run_buf, 1, '$'), (_, l) => CleanLine(l))
  endif
  var screen = TrimEnds(ScreenLines())
  if !empty(screen) && !SameTail(lines, screen)
    lines += screen
  endif
  lines = TrimEnds(lines)
  # 'termwinscroll' already limits the terminal.  Cap again so a huge buffer
  # cannot build a popup that Vim refuses to draw.
  if len(lines) > 10000
    lines = lines[-10000 : ]
  endif
  return lines
enddef

def SameTail(lines: list<string>, tail: list<string>): bool
  if empty(tail) || len(lines) < len(tail)
    return false
  endif
  var i = len(lines) - len(tail)
  for l in tail
    if lines[i] != l
      return false
    endif
    i += 1
  endfor
  return true
enddef

def LastText(lines: list<string>, fallback: string): string
  var i = len(lines) - 1
  while i >= 0
    if lines[i] !~ '^\s*$'
      return lines[i]
    endif
    i -= 1
  endwhile
  return fallback
enddef

def SelectedCount(): number
  return len(filter(copy(files), (_, f) => f.sel))
enddef

def FilesWord(n: number): string
  return n .. (n == 1 ? ' file' : ' files')
enddef

# "git commit" or "git push" in the hidden terminal.  On Unix the terminal is
# also GPG_TTY, so a passphrase prompt uses it.  GIT_TERMINAL_PROMPT is left
# alone, so an HTTPS prompt uses it too.
def StartTerm(args: list<string>): bool
  var cmd = GitCommand(args)
  if has('unix')
    cmd = ['sh', '-c', 'GPG_TTY=$(tty 2>/dev/null); export GPG_TTY; exec "$@"', 'sh'] + cmd
  endif
  run_rows = max([2, DialogRows() - 3])
  var id = run_id
  run_buf = term_start(cmd, {
    hidden: true,
    term_rows: run_rows,
    term_cols: max([10, cw]),
    exit_cb: (_, st) => {
      if id == run_id
        run_status = st
        timer_start(0, (_) => WaitFinished(id, 0))
      endif
    },
  })
  if run_buf == 0
    return false
  endif
  run_job = term_getjob(run_buf)
  if run_job == null || job_status(run_job) == 'fail'
    WipeTerm()
    return false
  endif
  return true
enddef

def Succeeded()
  var n = SelectedCount()
  var pushed = run_step == 'push'
  Close(true)
  avim#AfterGit()
  echomsg 'aVim: committed ' .. FilesWord(n) .. (pushed ? ' and pushed' : '')
enddef

def Cancelled()
  if run_step == 'push'
    var n = SelectedCount()
    Close(true)
    avim#AfterGit()
    echomsg 'aVim: committed ' .. FilesWord(n) .. ', the push was cancelled.'
    return
  endif
  EndRun('Cancelled, nothing was committed.')
enddef

# The commit landed.  Push, using the arguments chosen before it ran.
def StartPush()
  # The commit terminal is finished.  A callback that still fires from wiping
  # it must not be taken for the push.
  run_id += 1
  WipeTerm()
  run_seen = false
  run_settled = false
  run_cancels = 0
  run_status = 0
  run_step = 'push'
  run_start = reltime()
  run_spin = 0
  phase = 'busy'
  if empty(run_push) || !StartTerm(run_push)
    var n = SelectedCount()
    Close(true)
    avim#AfterGit()
    echomsg 'aVim: committed ' .. FilesWord(n) .. '. Could not run git push.'
    return
  endif
  Render()
enddef

# How this branch is pushed.  Only this branch, never --force, --all or
# --tags.  Refused before "git add" when there is nothing safe to push to.
def PushPlan(): dict<any>
  # symbolic-ref fails when HEAD is detached.  abbrev-ref prints "HEAD" then,
  # and also for a branch stored with another case, so it is not used.
  var sym = Git(['symbolic-ref', '--quiet', 'HEAD'])
  if !sym.ok || empty(sym.out) || stridx(sym.out[0], 'refs/heads/') != 0
    return {ok: false, error: 'A detached HEAD is not pushed from here.', args: []}
  endif
  var bname = sym.out[0][len('refs/heads/') : ]
  if bname == '' || !SafeName(bname)
    return {ok: false, error: 'This branch is not pushed from here.', args: []}
  endif
  var remotes = Git(['remote'])
  if !remotes.ok
    return {ok: false, error: 'git remote failed.', args: []}
  endif
  var names = filter(copy(remotes.out), (_, n) => SafeRemote(n))
  var tracked = Upstream(bname)
  if get(tracked, 'bad', false)
    return {ok: false, error: 'The upstream of this branch cannot be pushed from here.', args: []}
  endif
  if !empty(tracked)
    return {ok: true, error: '', args: ['push', tracked.remote,
          'HEAD:refs/heads/' .. tracked.dst]}
  endif
  if index(names, 'origin') >= 0
    return {ok: true, error: '', args: ['push', '-u', 'origin', 'HEAD']}
  endif
  if len(names) == 1
    return {ok: true, error: '', args: ['push', '-u', names[0], 'HEAD']}
  endif
  if empty(names)
    return {ok: false, error: 'There is no remote.', args: []}
  endif
  return {ok: false, error: 'This branch has no upstream, and there is no origin remote.', args: []}
enddef

# A name that must not be put on a git command line as an option or a refspec.
# "." is the local repository, which is not a push target.
def SafeName(name: string): bool
  return name != '' && name != '.' && name !~ '^-'
        && name !~ '[[:cntrl:][:space:]:?*~^\[\\]'
        && name !~ '\.\.' && name !~ '@{'
enddef

def SafeRemote(name: string): bool
  return SafeName(name)
enddef

# The remote and the branch name an upstream points at, or an empty dict.
# {bad: true} means an upstream is configured and it is not safe to push to.
def Upstream(bname: string): dict<any>
  if !SafeName(bname)
    return {bad: true}
  endif
  # The two keys are the upstream.  for-each-ref would treat a branch name as
  # a pattern, so a name with "*" would match more than this branch.
  var remote = Git(['config', '--get', 'branch.' .. bname .. '.remote'])
  var merge = Git(['config', '--get', 'branch.' .. bname .. '.merge'])
  if !remote.ok || !merge.ok || empty(remote.out) || empty(merge.out)
    return {}
  endif
  var rname = remote.out[0]
  var m = merge.out[0]
  if !SafeRemote(rname) || stridx(m, 'refs/heads/') != 0
    return {bad: true}
  endif
  var dst = m[len('refs/heads/') : ]
  if !SafeName(dst)
    return {bad: true}
  endif
  return {remote: rname, dst: dst}
enddef

def ShowError()
  var git_lines = CollectOutput()
  var kind = run_step == 'push' ? 'push' : 'commit'
  var fallback = (kind == 'push' ? 'git push failed' : 'git commit failed')
        .. ' (exit status ' .. run_status .. ')'
  var text = LastText(git_lines, fallback)
  var code = run_status
  # The text is copied.  A callback that fires while the terminal is wiped
  # must not open a second error.
  run_id += 1
  StopTimer()
  WipeTerm()
  DeleteTmp()
  phase = 'form'
  run_seen = false
  run_step = ''
  Fail(text, 1)
  if !OpenError(kind, git_lines, code) && kind == 'push' && IsOpen()
    var n = SelectedCount()
    Close(true)
    avim#AfterGit()
    echomsg 'aVim: committed ' .. FilesWord(n) .. ', the push failed.'
    return
  endif
  if IsOpen()
    Render()
  endif
enddef

def ErrorTitle(kind: string): string
  return kind == 'push' ? 'The push failed.' : 'The commit failed.'
enddef

def ErrorBody(kind: string, git_lines: list<string>, code: number): list<string>
  var body = ['exit status ' .. code .. '.']
  if kind == 'push'
    body = ['The commit was kept.'] + body
  endif
  if empty(git_lines)
    return body + ['', 'git wrote nothing.']
  endif
  return body + [''] + git_lines
enddef

# A dialog over the commit dialog.  Its buffer is the output, so the popup
# scrollbar and the mouse wheel scroll it.  Keys are handled in ErrorFilter.
def OpenError(kind: string, git_lines: list<string>, code: number): bool
  DismissError()
  error_kind = kind
  error_lines = ErrorBody(kind, git_lines, code)
  var rows = min([18, max([len(error_lines), 4]), max([&lines - 6, 3])])
  var pos = popup_getpos(dialog)
  if empty(pos)
    error_lines = []
    error_kind = ''
    return false
  endif
  var outer_h = rows + 2
  var outer_w = cw + 4
  var line = max([1, pos.line + max([0, (pos.height - outer_h) / 2])])
  var col = max([1, pos.col + max([0, (pos.width - outer_w) / 2])])
  var border = &encoding == 'utf-8'
        ? ['─', '│', '─', '│', '╭', '╮', '╯', '╰']
        : ['-', '|', '-', '|', '+', '+', '+', '+']
  error_popup = popup_create(error_lines, {
    line: line,
    col: col,
    pos: 'topleft',
    minwidth: cw,
    maxwidth: cw,
    minheight: rows,
    maxheight: rows,
    wrap: false,
    padding: [0, 1, 0, 1],
    border: [1, 1, 1, 1],
    borderchars: border,
    borderhighlight: ['AvimDlgErr'],
    highlight: 'AvimDlgNormal',
    title: ' ' .. ErrorTitle(kind) .. ' ',
    scrollbar: 1,
    mapping: false,
    drag: false,
    zindex: 320,
    filter: ErrorFilter,
    callback: OnErrorClose,
  })
  if error_popup == 0
    error_lines = []
    error_kind = ''
    return false
  endif
  # The shadow is placed from the popup's real size: a scrollbar adds a
  # column that the text width does not include.
  error_shadow = popup_create([''], {
    zindex: 319,
    pos: 'topleft',
    line: 1,
    col: 1,
    highlight: 'AvimDlgShadow',
    wrap: false,
  })
  MoveError()
  error_top = get(popup_getpos(error_popup), 'firstline', 1)
  return true
enddef

# Close the error dialog because the commit dialog is going away, or a new
# one is opening.  The callback sees error_popup already cleared and does not
# treat this as the user dismissing a failed push.
def DismissError()
  if error_popup == 0 && error_shadow == 0
    return
  endif
  var id = error_popup
  var sid = error_shadow
  error_popup = 0
  error_shadow = 0
  error_kind = ''
  error_lines = []
  error_top = 1
  if id != 0
    popup_close(id)
  endif
  if sid != 0
    popup_close(sid)
  endif
enddef

def OnErrorClose(id: number, _result: any)
  # DismissError() clears error_popup before it closes the popup, so this is
  # the user pressing Esc or CTRL-C.
  if error_popup == 0 || id != error_popup
    return
  endif
  var kind = error_kind
  error_popup = 0
  error_kind = ''
  error_lines = []
  error_top = 1
  if error_shadow != 0
    var sid = error_shadow
    error_shadow = 0
    popup_close(sid)
  endif
  if kind == 'push' && IsOpen()
    var n = SelectedCount()
    Close(true)
    avim#AfterGit()
    echomsg 'aVim: committed ' .. FilesWord(n) .. ', the push failed.'
    return
  endif
  if IsOpen()
    focus = 1
    Render()
  endif
enddef

# Keep the error dialog over the commit dialog after a resize.  The shadow
# copies the popup's real width, including the scrollbar.
def MoveError()
  if error_popup == 0 || !IsOpen()
    return
  endif
  var pos = popup_getpos(dialog)
  if empty(pos)
    return
  endif
  var width = min([cw, max([&columns - 4, 10])])
  popup_setoptions(error_popup, {minwidth: width, maxwidth: width})
  var epos = popup_getpos(error_popup)
  if empty(epos)
    return
  endif
  var line = max([1, pos.line + max([0, (pos.height - epos.height) / 2])])
  var col = max([1, pos.col + max([0, (pos.width - epos.width) / 2])])
  popup_setoptions(error_popup, {line: line, col: col})
  if error_shadow != 0
    popup_setoptions(error_shadow, {
      line: line + 1,
      col: col + 2,
      minwidth: epos.width,
      maxwidth: epos.width,
      minheight: epos.height,
      maxheight: epos.height,
    })
  endif
enddef

def WheelLines(): number
  # Three lines.  That is mouse_vert_step, and what the tests set it back to.
  # There is no 'mousescroll' option in this build, so the number is not read
  # from an option.  On the Windows GUI the system wheel setting can differ;
  # three lines is the fallback that GUI uses when the setting cannot be read.
  return 3
enddef

# Drop one leading modifier.  Shift, Ctrl, Alt and Command, and any mix of
# them, are a single prefix: K_SPECIAL, KS_MODIFIER, the mask.  The mouse
# button or the wheel is what follows, on every platform.
def BareKey(key: string): string
  if strpart(key, 0, 2) == "\x80\xfc"
    return strpart(key, 3)
  endif
  return key
enddef

def ErrorDelta(key: string): number
  var page = 1
  if error_popup != 0
    var pos = popup_getpos(error_popup)
    page = max([1, get(pos, 'core_height', 1) - 1])
  endif
  if key == 'j' || key == "\<Down>" || key == "\<C-E>"
    return 1
  endif
  if key == 'k' || key == "\<Up>" || key == "\<C-Y>"
    return -1
  endif
  # K_MOUSEUP arrives as MouseUp: the view moves toward later lines.
  # The ScrollWheel names are the same keys, accepted in case a terminal
  # reports the other spelling.  A modifier is ignored, so Shift-wheel does
  # not become a page.
  var bare = BareKey(key)
  if bare == "\<MouseUp>" || bare == "\<ScrollWheelDown>"
    return WheelLines()
  endif
  if bare == "\<MouseDown>" || bare == "\<ScrollWheelUp>"
    return -WheelLines()
  endif
  if key == "\<C-D>" || key == "\<PageDown>" || key == "\<C-F>"
    return page
  endif
  if key == "\<C-U>" || key == "\<PageUp>" || key == "\<C-B>"
    return -page
  endif
  if key == 'g' || key == "\<Home>"
    return -999999
  endif
  if key == 'G' || key == "\<End>"
    return 999999
  endif
  return 0
enddef

def ScrollError(delta: number, wheel: bool = false)
  if error_popup == 0 || delta == 0
    return
  endif
  var pos = popup_getpos(error_popup)
  if empty(pos)
    return
  endif
  var top = get(pos, 'firstline', 1)
  # The Windows GUI and the Windows console scroll a popup that has a
  # scrollbar when the pointer is over it, and then deliver the wheel here.
  # The line has already changed.  Adding the step again would scroll twice.
  # A wheel whose pointer is somewhere else, and every other platform, still
  # moves from here.
  if wheel && top != error_top
    error_top = top
    return
  endif
  var h = get(pos, 'core_height', 1)
  if h < 1
    h = 1
  endif
  top += delta
  var max_top = max([1, len(error_lines) - h + 1])
  if top < 1
    top = 1
  elseif top > max_top
    top = max_top
  endif
  popup_setoptions(error_popup, {firstline: top})
  var now = popup_getpos(error_popup)
  error_top = empty(now) ? top : get(now, 'firstline', top)
enddef

# A click on the scrollbar.  The filter has to take the click: returning
# false would let it through to the Commit Dialog, which consumes every key,
# and the scrollbar would never see it.  The same half-and-half rule as
# popup_handle_scrollbar_click().
def ScrollbarClick()
  var m = getmousepos()
  if get(m, 'winid', 0) != error_popup
    return
  endif
  var pos = popup_getpos(error_popup)
  if empty(pos) || !get(pos, 'scrollbar', 0)
    return
  endif
  # The scrollbar is the column just inside the right border.
  if get(m, 'wincol', 0) != pos.width - 1
    return
  endif
  var row = get(m, 'winrow', 0)
  if row < 2 || row >= pos.height
    return
  endif
  # winrow is 1-based.  The lower half moves toward later lines.
  ScrollError(row >= pos.height / 2 + 1 ? 1 : -1)
enddef

def ErrorFilter(id: number, key: string): bool
  # Mouse buttons and the wheel are KS_EXTRA, the same "\x80\xfd" prefix as
  # <CursorHold>.  They have to be recognized.  A key this filter does not
  # scroll on, including those internal events, moves the view by zero.
  var bare = BareKey(key)
  if bare == "\<LeftMouse>"
    ScrollbarClick()
    return true
  endif
  if key == "\<Esc>"
    popup_close(id)
    return true
  endif
  var delta = ErrorDelta(key)
  ScrollError(delta, bare == "\<MouseUp>" || bare == "\<ScrollWheelDown>"
        || bare == "\<MouseDown>" || bare == "\<ScrollWheelUp>")
  return true
enddef

# Stop what is running and go back to the form, with {text} as the status.
def EndRun(text: string, to_focus: number = -1)
  StopRun()
  phase = 'form'
  run_seen = false
  Fail(text, to_focus)
  Render()
enddef

def StopTimer()
  if run_timer != 0
    timer_stop(run_timer)
    run_timer = 0
  endif
enddef

# Stop the jobs, the timer and forget the terminal.
def StopRun()
  run_id += 1
  StopTimer()
  WipeTerm()
  DeleteTmp()
  run_step = ''
  run_push = []
  phase = 'form'
  run_seen = false
enddef

# Forget the hidden terminal without deciding that the run is over.
def WipeTerm()
  if run_job != null
    if job_status(run_job) == 'run'
      # Not "kill": git removes its lock file when it is told to stop.
      job_stop(run_job)
    endif
    run_job = null
  endif
  if run_buf != 0
    if bufexists(run_buf)
      execute 'silent! bwipeout!' run_buf
    endif
    run_buf = 0
  endif
enddef

def DeleteTmp()
  for f in run_tmp
    delete(f)
  endfor
  run_tmp = []
enddef

def Tick()
  # Errors here would be reported every 100 ms, and Vim stops a timer that
  # fails three times, with the dialog still saying that it is busy.
  try
    Update()
  catch
  endtry
enddef

def Update()
  if phase != 'busy' || !IsOpen()
    return
  endif
  run_spin += 1
  if !run_seen && run_buf != 0 && bufexists(run_buf)
    for l in ScreenLines()
      if l !~ '^\s*$'
        # Something was written, perhaps a question.
        run_seen = true
        break
      endif
    endfor
  endif
  Render()
enddef

# The status line while git runs.
def Progress(): string
  var frames = &encoding == 'utf-8'
        ? ['⠋', '⠙', '⠹', '⠸', '⠼', '⠴', '⠦', '⠧', '⠇', '⠏'] : ['|', '/', '-', '\']
  var secs = float2nr(reltimefloat(reltime(run_start)))
  var word = run_cancels > 0 ? 'Cancelling' : (run_step == 'push' ? 'Pushing' : 'Committing')
  return frames[run_spin % len(frames)] .. ' ' .. word
        .. ' ... ' .. secs .. 's  (Esc cancels)'
enddef

# The dialog shows the screen of the terminal while a hook is asking.
def RenderRun()
  var rows: list<dict<any>> = []
  add(rows, Build([[Clip(Progress(), cw), 'AvimDlgTitle']]))
  add(rows, Build([['', '']]))
  var lines = ScreenLines()
  for i in range(run_rows)
    add(rows, Build([[i < len(lines) ? Clip(lines[i], cw) : '', '']]))
  endfor
  add(rows, Build([['Keys go to git.  Ctrl-C or Esc cancels.', 'AvimDlgDim']]))
  popup_settext(dialog, rows)
enddef

# A key while git runs, or while its output is shown.
def RunKey(key: string)
  # Vim sends keys that are not typed, such as <CursorHold>, as "\x80\xfd" and
  # a number.  They are not for git, and they do not close the output.
  if key =~ "^\x80\xfd"
    return
  endif
  if key == "\<Esc>" || key == "\<C-C>"
    # Like in a terminal, the first one is CTRL-C for the program that runs,
    # then it is told to stop, and as a last resort it is killed.  Git does
    # not remove its lock file when it is killed.
    run_cancels += 1
    if run_buf != 0 && run_cancels == 1
      term_sendkeys(run_buf, "\<C-C>")
    elseif run_job != null
      job_stop(run_job, run_cancels >= 3 ? 'kill' : 'term')
    endif
    Render()
    return
  endif
  if run_seen && run_buf != 0 && bufexists(run_buf)
    term_sendkeys(run_buf, key)
  endif
enddef

# vim: sw=2 sts=2 et
