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
#        Commit
#
# The dialog is a popup window with a filter, that does all the key handling,
# also for the text area.  All files start selected.  What is selected is
# staged and committed when "Commit" is pressed, nothing else is touched: a
# file that is not selected keeps whatever state it has in the index.  Until
# then nothing is changed in the repository.
#
# The commit does not block the editor.  "git add" is a job.  "git commit" runs
# in a hidden terminal, so that its hooks and the gpg program have a terminal
# to ask a question on.  The dialog shows a spinner, and the screen of that
# terminal as soon as there is any output, and sends the keys that are typed
# to it.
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
# What has the focus: 0 files, 1 message, 2 button.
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
# typed in), "busy" (git is running) or "failed" (the output of git is shown
# until a key is typed).  "run_id" tells the callbacks of an old run that they
# are not needed anymore.
var phase = 'form'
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

# Open the dialog.
export def Open()
  if dialog != 0 && !empty(popup_getpos(dialog))
    return
  endif
  # A dialog that was closed from outside, with a commit that was running.
  StopRun()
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
  status = ''
  phase = 'form'
  was_terminal = mode() == 't'

  Measure()
  dialog = popup_create([''], {
    zindex: 300,
    line: 1,
    col: 1,
    pos: 'topleft',
    minwidth: cw,
    maxwidth: cw,
    minheight: hf + ht + 7,
    maxheight: hf + ht + 7,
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
  StopRun()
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
  StopRun()
  popup_clear(true)
  dialog = 0
  shadow = 0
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
  # label, status, button.
  var room = &lines - 12
  ht = room >= 11 ? 5 : 3
  hf = min([14, max([len(files), 3]), max([room - ht, 2])])
enddef

# Put the dialog in the middle of the screen, the shadow one column and one
# line off.
def Place()
  var outer_w = cw + 4
  var outer_h = hf + ht + 7 + 2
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
    minheight: hf + ht + 7,
    maxheight: hf + ht + 7,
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
  # The same green as the ribbon.
  highlight default AvimDlgSel ctermfg=16 ctermbg=149 guifg=#04200a guibg=#b7c83d cterm=bold gui=bold
  highlight default AvimDlgSelNC ctermbg=22 guibg=#14501a
  highlight default AvimDlgCursor ctermfg=16 ctermbg=149 guifg=#04200a guibg=#b7c83d
  highlight default AvimDlgBtn ctermfg=149 ctermbg=22 guifg=#b7c83d guibg=#14501a cterm=bold gui=bold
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
  var shown = phase == 'busy' ? Progress() : status
  add(rows, shown == '' ? Build([['', '']])
        : Build([[Clip(shown, cw), status_error && phase == 'form' ? 'AvimDlgErr' : 'AvimDlgDim']]))
  add(rows, Centered([[' Commit ', focus == 2 ? 'AvimDlgBtnFocus' : 'AvimDlgBtn']], ''))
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
  if phase != 'form'
    RunKey(key)
    return true
  endif
  if key == "\<Esc>" || key == "\<C-C>"
    Close()
    return true
  endif
  if key == "\<Tab>"
    focus = (focus + 1) % 3
  elseif key == "\<S-Tab>"
    focus = (focus + 2) % 3
  elseif focus == 0
    FilesKey(key)
  elseif focus == 1
    MsgKey(key)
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
  run_id += 1
  var id = run_id
  phase = 'busy'
  run_seen = false
  run_settled = false
  run_cancels = 0
  run_start = reltime()
  run_spin = 0
  run_status = 0
  run_tmp = [tempname()]
  writefile(split(text, "\n", true), run_tmp[0])
  run_timer = timer_start(100, (_) => Tick(), {repeat: -1})
  # Nothing reads from the terminal here, git does not ask anything for "add".
  # There is no output to wait for, "exit_cb" is enough.
  run_job = job_start(GitCommand(['add', '-A'] + PathArgs(chosen)), {
    in_io: 'null',
    out_io: 'null',
    err_io: 'null',
    exit_cb: (_, st) => {
      if id == run_id
        try
          AfterAdd(chosen, whole, st)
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

# "git add" is done: commit what has a change that is staged now.
def AfterAdd(chosen: list<string>, whole: bool, exit: number)
  if phase != 'busy'
    return
  endif
  if run_cancels > 0
    EndRun('Cancelled, nothing was committed.')
    return
  endif
  if exit != 0
    EndRun('git add failed')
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
  var args = GitCommand(['commit', '-q', '-F', run_tmp[0]] + (whole ? [] : PathArgs(paths)))
  if has('unix')
    # gpg asks for the passphrase on this terminal.
    args = ['sh', '-c', 'GPG_TTY=$(tty 2>/dev/null); export GPG_TTY; exec "$@"', 'sh'] + args
  endif
  run_rows = hf + ht + 7 - 3
  var id = run_id
  run_buf = term_start(args, {
    hidden: true,
    term_rows: run_rows,
    term_cols: cw,
    exit_cb: (_, st) => {
      if id == run_id
        run_status = st
        timer_start(0, (_) => WaitFinished(id, 0))
      endif
    },
  })
  if run_buf == 0
    EndRun('Cannot run git.')
    return
  endif
  run_job = term_getjob(run_buf)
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
  if term_getstatus(run_buf) !~ 'finished' && tries < 40
    timer_start(50, (_) => WaitFinished(id, tries + 1))
    return
  endif
  if run_status == 0
    var n = len(filter(copy(files), (_, f) => f.sel))
    Close(true)
    avim#AfterGit()
    echomsg 'aVim: committed ' .. n .. (n == 1 ? ' file' : ' files')
    return
  endif
  # The job is done, but the terminal may not have taken in the last of its
  # output yet: give it a moment before the screen is read.
  if !run_settled
    run_settled = true
    timer_start(150, (_) => WaitFinished(id, tries))
    return
  endif
  run_lines = ScreenLines()
  var msg_line = 'git commit failed (exit status ' .. run_status .. ')'
  for l in reverse(copy(run_lines))
    if l !~ '^\s*$'
      msg_line = l
      break
    endif
  endfor
  if run_cancels > 0
    EndRun('Cancelled, nothing was committed.')
  elseif run_seen || len(filter(copy(run_lines), (_, l) => l !~ '^\s*$')) > 0
    # What git and its hooks wrote stays on the screen until a key is typed.
    run_seen = true
    phase = 'failed'
    status = msg_line
    StopTimer()
    Render()
  else
    EndRun(msg_line)
  endif
enddef

# The lines of the screen of the terminal, without trailing white space.
def ScreenLines(): list<string>
  if run_buf == 0 || !bufexists(run_buf)
    return []
  endif
  return mapnew(range(1, run_rows), (_, n) => substitute(term_getline(run_buf, n), '\s\+$', '', ''))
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
  for f in run_tmp
    delete(f)
  endfor
  run_tmp = []
  phase = 'form'
  run_seen = false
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
  return frames[run_spin % len(frames)] .. ' ' .. (run_cancels > 0 ? 'Cancelling' : 'Committing')
        .. ' ... ' .. secs .. 's  (Esc cancels)'
enddef

# The dialog shows the screen of the terminal.
def RenderRun()
  var rows: list<dict<any>> = []
  var title = phase == 'failed' ? 'The commit failed.' : Progress()
  add(rows, Build([[Clip(title, cw), phase == 'failed' ? 'AvimDlgErr' : 'AvimDlgTitle']]))
  add(rows, Build([['', '']]))
  var lines = run_lines
  if phase == 'busy'
    lines = ScreenLines()
  endif
  for i in range(run_rows)
    add(rows, Build([[i < len(lines) ? Clip(lines[i], cw) : '', '']]))
  endfor
  add(rows, Build([[phase == 'failed' ? 'Press any key.'
        : 'Keys go to git.  Ctrl-C or Esc cancels.', 'AvimDlgDim']]))
  popup_settext(dialog, rows)
enddef

# A key while git runs, or while its output is shown.
def RunKey(key: string)
  # Vim sends keys that are not typed, such as <CursorHold>, as "\x80\xfd" and
  # a number.  They are not for git, and they do not close the output.
  if key =~ "^\x80\xfd"
    return
  endif
  if phase == 'failed'
    var text = status
    StopRun()
    phase = 'form'
    run_seen = false
    focus = 1
    Fail(text, 1)
    Render()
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
