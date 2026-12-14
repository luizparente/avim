vim9script

# aVim: the Commit Dialog
#
# Maintainer:	Luiz Parente
# Last Change:	2026 Dec 14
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
# also for the text area.  What is selected is only used when "Commit" is
# pressed, until then nothing is changed in the repository.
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
# What has the focus: 0 files, 1 message, 2 "Commit and push", 3 button.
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
var push = false
# A line below the check box: an error or information.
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

# Open the dialog.
export def Open()
  if dialog != 0 && !empty(popup_getpos(dialog))
    return
  endif
  dialog = 0
  shadow = 0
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
  push = false
  status = ''
  was_terminal = mode() == 't'

  Measure()
  dialog = popup_create([''], {
    zindex: 300,
    line: 1,
    col: 1,
    pos: 'topleft',
    minwidth: cw,
    maxwidth: cw,
    minheight: hf + ht + 8,
    maxheight: hf + ht + 8,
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
  if dialog == 0
    return
  endif
  draft = committed ? [] : (Message() == '' ? [] : copy(msg))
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

# Forget everything, for the tests.
export def Reset()
  popup_clear(true)
  dialog = 0
  shadow = 0
  err_dialog = 0
  err_shadow = 0
  err_was_terminal = false
  augroup avim_pusherr
    autocmd!
  augroup END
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

# Work out the size of the parts of the dialog.
def Measure()
  cw = max([min([&columns - 12, 86]), 28])
  # What is not the list or the message: title, empty line, label, empty line,
  # label, check box, status, button.
  var room = &lines - 13
  ht = room >= 11 ? 5 : 3
  hf = min([14, max([len(files), 3]), max([room - ht, 2])])
enddef

# Put the dialog in the middle of the screen, the shadow one column and one
# line off.
def Place()
  var outer_w = cw + 4
  var outer_h = hf + ht + 8 + 2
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
    minheight: hf + ht + 8,
    maxheight: hf + ht + 8,
  })
  Place()
  KeepVisible()
  Render()
enddef

def SetupHighlight()
  highlight default AvimDlgNormal ctermfg=252 ctermbg=235 guifg=#abb2bf guibg=#1e2127
  highlight default AvimDlgBorder ctermfg=10 ctermbg=235 guifg=#33ff33 guibg=#1e2127
  highlight default AvimDlgErrBorder ctermfg=204 ctermbg=235 guifg=#e06c75 guibg=#1e2127
  highlight default AvimDlgShadow ctermfg=NONE ctermbg=232 guifg=NONE guibg=#050505
  highlight default AvimDlgTitle ctermfg=10 guifg=#33ff33 cterm=bold gui=bold
  highlight default AvimDlgLabel ctermfg=250 guifg=#abb2bf cterm=bold gui=bold
  highlight default AvimDlgLabelFocus ctermfg=10 guifg=#33ff33 cterm=bold gui=bold
  highlight default AvimDlgBox ctermfg=10 guifg=#33ff33
  highlight default AvimDlgDim ctermfg=244 guifg=#7f848e
  highlight default AvimDlgErr ctermfg=204 guifg=#e06c75 cterm=bold gui=bold
  highlight default AvimDlgInput ctermbg=238 guibg=#2c313a
  # The same green as the ribbon.
  highlight default AvimDlgSel ctermfg=16 ctermbg=10 guifg=#04200a guibg=#33ff33 cterm=bold gui=bold
  highlight default AvimDlgSelNC ctermbg=22 guibg=#14501a
  highlight default AvimDlgCursor ctermfg=16 ctermbg=10 guifg=#04200a guibg=#33ff33
  highlight default AvimDlgBtn ctermfg=10 ctermbg=22 guifg=#33ff33 guibg=#14501a cterm=bold gui=bold
  highlight default link AvimDlgBtnFocus AvimDlgSel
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
  add(rows, Build([[push ? '[x]' : '[ ]', 'AvimDlgBox'],
        [' Commit and push', '']], focus == 2 ? 'AvimDlgSel' : ''))
  add(rows, status == '' ? Build([['', '']])
        : Build([[Clip(status, cw), status_error ? 'AvimDlgErr' : 'AvimDlgDim']]))
  var button = push ? ' Commit and push ' : ' Commit '
  add(rows, Centered([[button, focus == 3 ? 'AvimDlgBtnFocus' : 'AvimDlgBtn']], ''))
  popup_settext(dialog, rows)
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
    if key == ' ' || key == "\<CR>" || key == 'x'
      push = !push
    endif
  elseif key == ' ' || key == "\<CR>" || key == "\<NL>"
    if Commit()
      return true
    endif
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
    # Text.  Keys that start with the byte 0x80 are special keys.
    msg[mrow] = before .. key .. after
    mcol += strchars(key)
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

def FirstError(out: list<string>): string
  for l in out
    if l !~ '^\s*$'
      return substitute(l, '^\(fatal\|error\): ', '', '')
    endif
  endfor
  return 'git failed'
enddef

# Stage what is selected, unstage the rest and commit.  Return TRUE when the
# dialog was closed.
def Commit(): bool
  var chosen = mapnew(filter(copy(files), (_, f) => f.sel), (_, f) => f.path)
  var others = mapnew(filter(copy(files), (_, f) => !f.sel), (_, f) => f.path)
  var text = Message()
  if empty(chosen)
    Fail('Select at least one file.', 0)
    return false
  endif
  if text == ''
    Fail('Write a commit message.', 1)
    return false
  endif
  var res = Git(['add', '-A', '--'] + chosen)
  if !res.ok
    Fail(FirstError(res.out))
    return false
  endif
  if !empty(others)
    # Fails without a message when there are no commits yet, and then nothing
    # could have been staged by "git add" for them.
    Git(['reset', '-q', '--'] + others)
  endif
  var tmp = tempname()
  writefile(split(text, "\n", true), tmp)
  res = Git(['commit', '-q', '-F', tmp])
  delete(tmp)
  if !res.ok
    Fail(FirstError(res.out))
    return false
  endif
  var do_push = push
  var name = branch
  Close(true)
  avim#AfterGit()
  if do_push
    Push(name)
  else
    echomsg 'aVim: committed ' .. len(chosen) .. (len(chosen) == 1 ? ' file' : ' files')
  endif
  return true
enddef

# Push in the background.  A branch that has no upstream yet gets one.
def Push(name: string)
  var top = root
  var upstream = Git(['rev-parse', '--abbrev-ref', '--symbolic-full-name', '@{u}'])
  var args: list<string>
  if upstream.ok
    args = ['push']
  else
    var remotes = Git(['remote']).out
    if empty(remotes)
      ShowPushError(['Committed, but not pushed: there is no remote.'])
      return
    endif
    args = ['push', '-u', index(remotes, 'origin') >= 0 ? 'origin' : remotes[0], 'HEAD']
  endif
  echomsg 'aVim: committed, pushing...'
  var out: list<string> = []
  # The job may end before all its output was read, and the other way around:
  # wait for both.
  var state = {code: -1, closed: false}
  var Finish = () => {
    if state.code < 0 || !state.closed
      return
    endif
    if state.code == 0
      Notify(['Pushed ' .. (name == '' ? 'HEAD' : name) .. '.'], false)
    else
      ShowPushError(empty(out) ? ['git push failed with exit code ' .. state.code .. '.'] : out)
    endif
  }
  try
    job_start(['git', '-C', top] + args, {
      in_io: 'null',
      out_io: 'pipe',
      err_io: 'out',
      env: {GIT_TERMINAL_PROMPT: '0'},
      out_cb: (ch, line) => {
        add(out, line)
      },
      close_cb: (ch) => {
        state.closed = true
        Finish()
      },
      exit_cb: (j, code) => {
        state.code = code
        Finish()
      },
    })
  catch
    ShowPushError(['Could not run git push:', v:exception])
  endtry
enddef

# Push error {{{1

# When "git push" fails a second modal dialog, on top of everything, shows what
# git said in a panel that scrolls, with an OK button:
#
#   Push failed
#
#   The remote has changes that your branch does not have ...   (when behind)
#
#   Git output  (lines 1-8 of 20)
#   ! [rejected]  main -> main (fetch first)
#   error: failed to push some refs to ...
#
#                  OK
#
# The commit was made, only the push failed.

const BEHIND_HINT = 'Your branch is behind the remote: the remote has changes that you do not have yet.  Your commit was made but not pushed.  Pull the remote changes first (git pull), then push again.'

# The popup windows, zero when closed.
var err_dialog = 0
var err_shadow = 0
# What git wrote, as lines that fit in the panel.
var err_text: list<string> = []
var err_hint: list<string> = []
# What has the focus: 0 the output, 1 the button.
var err_focus = 0
# The first line of the output that is shown, and the rows and width of it.
var err_top = 0
var err_rows = 0
var err_w = 0
var err_was_terminal = false

# Whether the output of "git push" says that the remote has commits that the
# branch does not have.  The words of the status lines are not translated.
def PushIsBehind(out: list<string>): bool
  var text = join(out, "\n")
  return (text =~# 'rejected' && text =~# '\(fetch first\|non-fast-forward\)')
        || text =~# 'tip of your current branch is behind'
        || text =~# 'remote contains work that you do'
enddef

# Split "text" in lines of at most "w" cells.
def WrapChars(text: string, w: number): list<string>
  var res: list<string> = []
  var cur = ''
  for ch in split(text, '\zs')
    if strdisplaywidth(cur .. ch) > w
      add(res, cur)
      cur = ch
    else
      cur ..= ch
    endif
  endfor
  add(res, cur)
  return res
enddef

# Split "text" in lines of at most "w" cells, at spaces.
def WrapWords(text: string, w: number): list<string>
  var res: list<string> = []
  var cur = ''
  for word in split(text, ' ')
    if cur != '' && strdisplaywidth(cur .. ' ' .. word) > w
      add(res, cur)
      cur = word
    else
      cur = cur == '' ? word : cur .. ' ' .. word
    endif
  endfor
  add(res, cur)
  return res
enddef

# Show the push error, "out" is what git wrote.
export def ShowPushError(out: list<string>)
  echomsg 'aVim: the push failed'
  if err_dialog != 0 && !empty(popup_getpos(err_dialog))
    ErrClose()
  endif
  SetupHighlight()
  err_was_terminal = mode() == 't'
  err_focus = 0
  err_top = 0
  var lines = copy(out)
  if len(lines) > 1000
    lines = lines[-1000 : ]
  endif
  err_hint = PushIsBehind(out) ? [BEHIND_HINT] : []
  err_text = []
  for l in lines
    # No control characters: git uses a CR for its progress.
    var clean = substitute(substitute(l, '\t', '    ', 'g'), '[[:cntrl:]]', '', 'g')
    extend(err_text, WrapChars(clean, 80))
  endfor
  if empty(err_text)
    err_text = ['(git wrote nothing)']
  endif
  ErrMeasure()
  err_dialog = popup_create([''], {
    zindex: 320,
    line: 1,
    col: 1,
    pos: 'topleft',
    minwidth: err_w,
    maxwidth: err_w,
    wrap: false,
    padding: [0, 1, 0, 1],
    border: [1, 1, 1, 1],
    borderchars: &encoding == 'utf-8'
          ? ['─', '│', '─', '│', '╭', '╮', '╯', '╰']
          : ['-', '|', '-', '|', '+', '+', '+', '+'],
    borderhighlight: ['AvimDlgErrBorder'],
    highlight: 'AvimDlgNormal',
    modal: true,
    mapping: false,
    drag: false,
    filter: ErrFilter,
  })
  err_shadow = popup_create([''], {
    zindex: 319,
    pos: 'topleft',
    line: 1,
    col: 1,
    highlight: 'AvimDlgShadow',
    wrap: false,
  })
  ErrPlace()
  ErrRender()
  augroup avim_pusherr
    autocmd!
    autocmd VimResized * ErrResize()
  augroup END
enddef

# The size: the output is cut to fit what the screen has room for.
def ErrMeasure()
  err_w = max([min([&columns - 12, 86]), 28])
  if len(err_hint) > 0
    err_hint = WrapWords(BEHIND_HINT, err_w)
  endif
  # Title, empty line, label, empty line and button, and the hint with an
  # empty line, the border and a margin.
  var fixed = 5 + (empty(err_hint) ? 0 : len(err_hint) + 1) + 2 + 2
  # Wrap what git wrote at the width that is available.
  var wide: list<string> = []
  for l in err_text
    extend(wide, WrapChars(l, err_w))
  endfor
  err_text = wide
  err_rows = max([2, min([12, max([len(err_text), 3]), &lines - fixed])])
  err_top = max([0, min([err_top, len(err_text) - err_rows])])
enddef

def ErrHeight(): number
  return 5 + (empty(err_hint) ? 0 : len(err_hint) + 1) + err_rows
enddef

def ErrPlace()
  var outer_w = err_w + 4
  var outer_h = ErrHeight() + 2
  var line = max([1, (&lines - outer_h) / 2 + 1])
  var col = max([1, (&columns - outer_w) / 2 + 1])
  popup_setoptions(err_dialog, {
    line: line,
    col: col,
    pos: 'topleft',
    minheight: ErrHeight(),
    maxheight: ErrHeight(),
    minwidth: err_w,
    maxwidth: err_w,
  })
  popup_setoptions(err_shadow, {
    line: line + 1,
    col: col + 2,
    minwidth: outer_w,
    maxwidth: outer_w,
    minheight: outer_h,
    maxheight: outer_h,
  })
enddef

def ErrResize()
  if !ErrIsOpen()
    return
  endif
  ErrMeasure()
  ErrPlace()
  ErrRender()
enddef

export def ErrRender()
  if !ErrIsOpen()
    return
  endif
  var rows: list<dict<any>> = []
  add(rows, Build([['Push failed', 'AvimDlgErr']]))
  add(rows, Build([['', '']]))
  if !empty(err_hint)
    for l in err_hint
      add(rows, Build([[l, 'AvimDlgTitle']]))
    endfor
    add(rows, Build([['', '']]))
  endif
  var n = len(err_text)
  add(rows, Label('Git output', err_focus == 0,
        n > err_rows ? '  (lines ' .. (err_top + 1) .. '-' .. (err_top + err_rows)
        .. ' of ' .. n .. ')' : ''))
  for i in range(err_rows)
    var idx = err_top + i
    add(rows, Build([[PadTo(idx < n ? err_text[idx] : '', err_w), '']], 'AvimDlgInput'))
  endfor
  add(rows, Build([['', '']]))
  var w = Width([[' OK ', '']])
  add(rows, Build([[repeat(' ', max([0, (err_w - w) / 2])), ''],
        [' OK ', err_focus == 1 ? 'AvimDlgBtnFocus' : 'AvimDlgBtn']]))
  popup_settext(err_dialog, rows)
enddef

def ErrFilter(id: number, key: string): bool
  if key == "\<Esc>" || key == "\<C-C>"
    ErrClose()
    return true
  endif
  if key == "\<Tab>" || key == "\<S-Tab>"
    err_focus = 1 - err_focus
  elseif err_focus == 1
    if key == ' ' || key == "\<CR>" || key == "\<NL>"
      ErrClose()
      return true
    endif
  else
    var last = max([0, len(err_text) - err_rows])
    if key == 'j' || key == "\<Down>" || key == "\<C-N>"
      err_top += 1
    elseif key == 'k' || key == "\<Up>" || key == "\<C-P>"
      err_top -= 1
    elseif key == "\<ScrollWheelDown>"
      err_top += 3
    elseif key == "\<ScrollWheelUp>"
      err_top -= 3
    elseif key == "\<PageDown>" || key == "\<C-F>" || key == ' '
      err_top += err_rows
    elseif key == "\<PageUp>" || key == "\<C-B>"
      err_top -= err_rows
    elseif key == 'g' || key == "\<Home>"
      err_top = 0
    elseif key == 'G' || key == "\<End>"
      err_top = last
    endif
    err_top = max([0, min([err_top, last])])
  endif
  ErrRender()
  return true
enddef

export def ErrClose()
  if err_dialog == 0
    return
  endif
  popup_close(err_dialog)
  popup_close(err_shadow)
  err_dialog = 0
  err_shadow = 0
  augroup avim_pusherr
    autocmd!
  augroup END
  if err_was_terminal && mode() != 't' && &buftype == 'terminal'
    # The cursor was typing in a job, as it was before the dialog came.
    feedkeys('i', 'n')
  endif
  err_was_terminal = false
enddef

# Whether the push error is shown.
export def ErrIsOpen(): bool
  return err_dialog != 0 && !empty(popup_getpos(err_dialog))
enddef

# The window ID of the push error, zero when it is closed.
export def ErrPopup(): number
  return err_dialog
enddef

def Notify(lines: list<string>, error: bool)
  echomsg 'aVim: ' .. lines[0]
  popup_notification(lines, {
    time: error ? 10000 : 3000,
    highlight: error ? 'AvimDlgErr' : 'AvimDlgTitle',
    border: [1, 1, 1, 1],
    borderchars: &encoding == 'utf-8'
          ? ['─', '│', '─', '│', '╭', '╮', '╯', '╰']
          : ['-', '|', '-', '|', '+', '+', '+', '+'],
    borderhighlight: ['AvimDlgBorder'],
    padding: [0, 1, 0, 1],
  })
enddef

# vim: sw=2 sts=2 et
