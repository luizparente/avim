vim9script

# aVim: the Agentic Vim window layout
#
# Maintainer:	Luiz Parente
# Last Change:	2026 Dec 15
#
# A green ribbon at the top, and four panels (the two explorers share the left
# side, one is shown at a time):
#
#   +--------------------------------------+
#   | aVim                                 |
#   +-------------+------------------------+
#   |             | Agent | file1 | file2  |
#   |  Diff       +------------------------+
#   |  Explorer   |  Main Panel            |
#   |             +------------------------+
#   |             |  Built-In Terminal     |
#   |  * branch   |                        |
#   +-------------+------------------------+
#
# See ":help avim".

const PANELS = ['diff', 'main', 'term']

# Window-ID of each panel, filled in by Layout().
var win_ids: dict<number> = {}
# Buffers shown as tabs in the Main Panel.  The first one is the Agent.
var tabs: list<number> = []
var refresh_timer = -1
var git_busy = false
# When the git that is running now was started.  Git is stopped when it takes
# longer than GIT_TIMEOUT, so that the Diff Explorer cannot freeze for good
# (a lock, a slow disk, a command that asks something).
var git_started = reltime()
const GIT_TIMEOUT = 20000
# Top directory of the git repository, empty when unknown.
var git_root = ''
var git_root_cwd = ''
# Result of the last "git status", so that a resize can redraw it.
var last_data: dict<any> = {}

# The left panel shows one of two views, each in a buffer of its own: the Diff
# Explorer ("diff") and the File Explorer ("files").
const VIEWS = ['diff', 'files']
const LEFT_STATUSLINE = '%{%avim#BranchLine()%}%='
var left_bufs: dict<number> = {}
# What was drawn last, for each view.
var last_render: dict<list<any>> = {}
# The directories that are open, for each view.  Everything is closed at
# first.  A directory is its path from the top directory.
var open_dirs: dict<dict<bool>> = {diff: {}, files: {}}
# Line number (as a string) to the item on that line, for each view.  An item
# is a Dictionary with "kind" ("dir" or "file") and "path".
var view_items: dict<dict<dict<any>>> = {diff: {}, files: {}}
# The item the cursor was on when the view was last left.
var cursor_key: dict<string> = {diff: '', files: ''}

# Text property types used in the Diff Explorer, and their highlight groups.
const PROP_TYPES = [
  'AvimTitle', 'AvimBranch', 'AvimSection', 'AvimCount', 'AvimName',
  'AvimDir', 'AvimAdd', 'AvimDel', 'AvimMod', 'AvimNew', 'AvimOther',
  'AvimDirIcon', 'AvimFileIcon', 'AvimTab', 'AvimTabActive', 'AvimTabFill',
]

# Called once Vim has finished starting up.
export def Start()
  if get(g:, 'avim_disable', false) || !has('terminal') || &diff
    return
  endif
  # The panels are for working in a terminal.  Not when the output goes to a
  # pipe ("avim | grep word"), when the text comes from a pipe ("cmd | avim -")
  # or in Ex mode, such as "avim -es" for a script.
  if !has('gui_running')
    var no_tty = !has('ttyin') || !has('ttyout')
    if no_tty || mode(1) =~# '^c'
      return
    endif
  endif
  # The files that were given on the command line, "avim file1 file2".  Making
  # the layout replaces the window that shows them.
  var args = mapnew(argv(), (_, f) => fnamemodify(f, ':p'))
  var first = bufname() == '' ? '' : fnamemodify(bufname(), ':p')
  var pos = getcurpos()
  Setup()
  OpenArgs(args, first, pos)
enddef

# Open the files of the command line as tabs of the Main Panel, in the order
# they were given.  The first one is shown, with the cursor where it was left
# by "+cmd", "-c" or a search.  Directories are not opened: the File Explorer
# is for those.
def OpenArgs(args: list<string>, first: string, pos: list<number>)
  var shown = 0
  for f in args
    if isdirectory(f)
      continue
    endif
    win_execute(win_ids.main, 'silent! hide edit ' .. fnameescape(f))
    if shown == 0
      shown = bufnr(f)
    endif
  endfor
  if shown <= 0
    return
  endif
  ShowBuffer(shown)
  if first != '' && fnamemodify(bufname(shown), ':p') == first
    win_execute(win_ids.main, 'cursor(' .. pos[1] .. ', ' .. pos[2] .. ')')
  endif
  Goto('main')
enddef

export def Setup()
  SetupHighlight()
  SetupBorders()
  Layout()
  SetupMappings()
  SetupAutocmds()
  Refresh()
  RedrawView('files')
  Stop()
  refresh_timer = timer_start(2000, (_) => Tick(), {repeat: -1})
enddef

# What the timer does.  An error here would be reported again and again, and
# after three of them in a row Vim stops the timer, and the explorers would no
# longer be updated.  So each part is on its own and errors are not reported.
def Tick()
  # A question that waits for an answer (":confirm", hit-enter) would be drawn
  # over.  The next tick does it.
  if mode(1) =~ '^r'
    return
  endif
  try
    Refresh()
  catch
  endtry
  try
    RedrawView('files')
  catch
  endtry
  try
    RedrawTabs()
  catch
  endtry
enddef

# Stop updating the Diff Explorer.
export def Stop()
  if refresh_timer != -1
    timer_stop(refresh_timer)
    refresh_timer = -1
  endif
enddef

# Make the panels ordinary windows and buffers again.  Only for tests, that
# need to clean up.
export def Release()
  Stop()
  for info in getwininfo()
    win_execute(info.winid, 'unlet! w:avim_panel')
  endfor
  for info in getbufinfo()
    silent! remove(getbufvar(info.bufnr, ''), 'avim_panel')
  endfor
enddef

# Layout {{{1

def Layout()
  # Start with everything closed and nothing drawn.
  last_data = {}
  last_render = {}
  left_bufs = {}
  open_dirs = {diff: {}, files: {}}
  view_items = {diff: {}, files: {}}
  cursor_key = {diff: '', files: ''}
  tabs = []
  picker_buf = 0

  var left_width = max([28, min([44, &columns / 4])])
  var term_rows = max([6, &lines / 4])

  only!

  # Main Panel: takes the whole window first, the others are split off it.
  # Its first tab is the Agent: the harness that was chosen with
  # g:avim_harness, or the choice of one.
  win_ids.main = win_getid()
  var preset = get(g:, 'avim_harness', '')
  if preset != ''
    StartAgent(preset)
  else
    ShowPicker()
  endif

  # Built-In Terminal: below the Main Panel only.
  # ++noclose: without it Vim tries to close the window when the shell ends,
  # which a panel does not allow.
  execute 'belowright terminal ++noclose ++rows=' .. term_rows
  win_ids.term = win_getid()
  term_started = reltime()
  WatchJob(bufnr(), 'term')
  setlocal winfixheight
  # <Esc> leaves Terminal-Job mode, where <Space> and <Tab> go to the shell,
  # to get to Standard Mode and the panel keys.  Not in the Main Panel, an
  # agent uses <Esc> itself.
  tnoremap <buffer> <Esc> <C-\><C-N>
  LeaveJobMapping()

  # The tabs of the Main Panel: one line above it.
  win_gotoid(win_ids.main)
  leftabove new
  resize 1
  win_ids.tabs = win_getid()
  setlocal buftype=nofile bufhidden=hide noswapfile nobuflisted
  setlocal nonumber norelativenumber nowrap nolist nospell nocursorline
  setlocal signcolumn=no foldcolumn=0 winfixheight
  silent file Main\ Panel\ Tabs
  setlocal nomodifiable

  # Diff Explorer: full height at the far left.
  win_gotoid(win_ids.main)
  topleft vertical new
  execute 'vertical resize ' .. left_width
  win_ids.diff = win_getid()
  setlocal buftype=nofile bufhidden=hide noswapfile nobuflisted
  setlocal nonumber norelativenumber nowrap nolist nospell
  setlocal signcolumn=no foldcolumn=0 nocursorline winfixwidth
  silent file Diff\ Explorer
  SetupExplorerBuffer('diff')
  left_bufs.diff = bufnr()
  # The File Explorer is in the same window, in a buffer of its own.
  enew
  silent file File\ Explorer
  SetupExplorerBuffer('files')
  left_bufs.files = bufnr()
  execute 'buffer ' .. left_bufs.diff

  for name in PANELS + ['tabs']
    # This variable also makes Vim refuse to close the window, see
    # win_is_avim_panel() in window.c.
    setwinvar(win_ids[name], 'avim_panel', name)
    # The status line is the (slim) border below each panel.
    setwinvar(win_ids[name], '&statusline', '%=')
  endfor
  # The border below the left panel also shows the branch.
  setwinvar(win_ids.diff, '&statusline', LEFT_STATUSLINE)
  # The border at the bottom, in the corner, shows the mode.
  setwinvar(win_ids.term, '&statusline', '%=%{%avim#ModeLabel()%}')

  win_gotoid(win_ids.main)
  RedrawTabs()
enddef

# The options and keys of the buffer of a view of the left panel.
def SetupExplorerBuffer(view: string)
  setlocal buftype=nofile bufhidden=hide noswapfile nobuflisted
  setlocal nomodifiable
  b:avim_view = view
  # Makes Vim refuse to delete the buffer, also when it is not shown.
  b:avim_panel = view
  nnoremap <buffer> <silent> <CR> <ScriptCmd>Activate()<CR>
  nnoremap <buffer> <silent> <Space> <ScriptCmd>Activate()<CR>
  nnoremap <buffer> <silent> <Right> <ScriptCmd>SetDir(true)<CR>
  nnoremap <buffer> <silent> l <ScriptCmd>SetDir(true)<CR>
  nnoremap <buffer> <silent> <Left> <ScriptCmd>SetDir(false)<CR>
  nnoremap <buffer> <silent> h <ScriptCmd>SetDir(false)<CR>
enddef

# Navigation {{{1

# Output of a terminal is suspended in Terminal-Normal mode.  Before leaving
# one, go back to Terminal-Job mode (what "i" does) so that the Main Panel and
# the Built-In Terminal keep updating while the cursor is somewhere else.
def ResumeTerminal()
  if &buftype == 'terminal' && term_getstatus(bufnr()) =~ 'normal'
    normal! i
  endif
enddef

# Arrive in Terminal-Normal mode when the current window has a terminal.
# Agent harness {{{1

# What the Agent tab offers: the label, the command that is started and what is
# said about it.  An empty command is asked for.
const HARNESSES = [
  {label: 'Claude', cmd: 'claude', note: 'starts `claude`'},
  {label: 'Copilot', cmd: 'copilot', note: 'starts `copilot`'},
  {label: 'Other', cmd: '', note: 'type the command to start'},
]
# The buffer with the choice, and the line that is selected.
var picker_buf = 0
var picker_sel = 0
var picker_error = ''
# TRUE while the agent is being started, its buffer is not a file for a tab.
var starting_agent = false

# Show the choice of a harness in the Main Panel, as its first tab.
def ShowPicker()
  enew
  picker_buf = bufnr()
  if empty(tabs)
    tabs = [picker_buf]
  else
    # the agent ended: only its place in the tabs is taken
    tabs[0] = picker_buf
  endif
  picker_sel = 0
  picker_error = ''
  setlocal buftype=nofile bufhidden=hide noswapfile nobuflisted
  setlocal nonumber norelativenumber nowrap nolist nospell nocursorline
  setlocal signcolumn=no foldcolumn=0 statusline=%=
  b:avim_panel = 'main'
  nnoremap <buffer> <silent> j <ScriptCmd>MovePicker(1)<CR>
  nnoremap <buffer> <silent> <Down> <ScriptCmd>MovePicker(1)<CR>
  nnoremap <buffer> <silent> k <ScriptCmd>MovePicker(-1)<CR>
  nnoremap <buffer> <silent> <Up> <ScriptCmd>MovePicker(-1)<CR>
  nnoremap <buffer> <silent> <CR> <ScriptCmd>ChoosePicker(picker_sel)<CR>
  for i in range(len(HARNESSES))
    execute 'nnoremap <buffer> <silent> ' .. (i + 1) .. ' <ScriptCmd>ChoosePicker(' .. i .. ')<CR>'
  endfor
  RenderPicker()
enddef

# Draw the choice at the top-left of the Main Panel.
def RenderPicker()
  if picker_buf == 0 || !bufexists(picker_buf) || get(tabs, 0, -1) != picker_buf
    return
  endif
  var utf8 = &encoding == 'utf-8'
  var items: list<string> = []
  for i in range(len(HARNESSES))
    var h = HARNESSES[i]
    items->add((i == picker_sel ? (utf8 ? ' ▸ ' : ' > ') : '   ') .. (i + 1) .. '  '
          .. printf('%-11S', h.label .. (h.cmd == '' ? '...' : '')) .. h.note)
  endfor
  var width = max(mapnew(items, (_, l) => strdisplaywidth(l))) + 3
  var left = 1
  var top = 1
  var pad = repeat(' ', left)
  var lines = repeat([''], top)
  add(lines, pad .. 'Choose the agent harness')
  add(lines, '')
  var first = len(lines) + 1
  for l in items
    add(lines, pad .. PadRight(l, width))
  endfor
  add(lines, '')
  add(lines, pad .. ' Enter: start    j/k: move    1-' .. len(HARNESSES) .. ': pick')
  add(lines, picker_error == '' ? '' : pad .. ' ' .. picker_error)

  setbufvar(picker_buf, '&modifiable', true)
  silent deletebufline(picker_buf, 1, '$')
  setbufline(picker_buf, 1, lines)
  for type in ['AvimTitle', 'AvimDir', 'AvimDel']
    prop_remove({type: type, bufnr: picker_buf, all: true})
  endfor
  prop_remove({type: 'AvimSelected', bufnr: picker_buf, all: true})
  prop_add(top + 1, left + 1, {bufnr: picker_buf, type: 'AvimTitle', length: 24})
  var row = first + picker_sel
  prop_add(row, left + 1, {bufnr: picker_buf, type: 'AvimSelected',
        length: strlen(lines[row - 1]) - left})
  prop_add(first + len(items) + 1, left + 1, {bufnr: picker_buf, type: 'AvimDir',
        length: strlen(lines[first + len(items)]) - left})
  if picker_error != ''
    prop_add(first + len(items) + 2, left + 2, {bufnr: picker_buf, type: 'AvimDel',
          length: strlen(picker_error)})
  endif
  setbufvar(picker_buf, '&modifiable', false)
  # Make sure nothing that was on the screen before shines through.
  redraw!
enddef

def PadRight(text: string, w: number): string
  var dw = strdisplaywidth(text)
  return dw >= w ? text : text .. repeat(' ', w - dw)
enddef

def MovePicker(step: number)
  picker_sel = (picker_sel + step + len(HARNESSES)) % len(HARNESSES)
  picker_error = ''
  RenderPicker()
enddef

def ChoosePicker(idx: number)
  picker_sel = idx
  picker_error = ''
  var h = HARNESSES[idx]
  var cmd = h.cmd
  if cmd == ''
    # Any command, as it would be typed in a shell.
    cmd = trim(input('Command to start: ', '', 'shellcmd'))
    redraw
    if cmd == ''
      RenderPicker()
      return
    endif
  elseif !executable(cmd)
    picker_error = cmd .. ' was not found in $PATH.'
    RenderPicker()
    return
  endif
  RenderPicker()
  StartAgent(cmd)
enddef

# Start "cmd" in the Main Panel, in place of the choice (if it is shown), as
# its first tab.  "cmd" is run by the shell, so that anything that can be typed
# there works.
export def StartAgent(cmd: string)
  var win = win_ids.main
  var old = winbufnr(win)
  var from = win_getid()
  win_gotoid(win)
  starting_agent = true
  var nr = 0
  try
    nr = term_start(has('win32') ? [&shell, &shellcmdflag, cmd] : [&shell, '-c', cmd],
          {curwin: true})
  finally
    starting_agent = false
  endtry
  if nr == 0
    win_gotoid(from)
    return
  endif
  var was_picker = old == picker_buf && old != nr
  if empty(tabs)
    tabs = [nr]
  elseif was_picker || index(tabs, old) == 0
    tabs[0] = nr
  endif
  b:avim_panel = 'main'
  WatchJob(nr, 'main')
  # OnBufWinEnter() did nothing, the border must be the slim one again, not
  # the default status line with the name and the ruler.
  setlocal statusline=%=
  # <S-Esc> leaves Terminal-Job mode, so that the keys of the panels work
  # again.  The agent keeps <Esc> for itself.
  LeaveJobMapping()
  if was_picker
    # The choice is not needed any more.
    silent! remove(getbufvar(old, ''), 'avim_panel')
    execute 'silent! bwipeout ' .. old
    picker_buf = 0
  endif
  if from != win
    win_gotoid(from)
  endif
  RedrawTabs()
enddef

# When the job of the Agent or of the Built-In Terminal ends the panel would
# show a dead terminal for good, as a panel cannot be closed.  The Agent goes
# back to the choice of a harness, with what the job said last, the shell of the
# Built-In Terminal is started again.  A shell that ends right after it was
# started is not started again and again, that would never end.
const TERM_MIN_LIFETIME = 3000
var term_started = reltime()

def WatchJob(nr: number, panel: string)
  var job = term_getjob(nr)
  if job == v:null
    return
  endif
  job_setoptions(job, {exit_cb: (j, status) => {
    # Not now: the terminal buffer is not finished yet.
    timer_start(0, (_) => JobEnded(nr, panel, status, 0, false))
  }})
  if job_status(job) != 'run'
    # It ended before the callback was set.
    timer_start(0, (_) => JobEnded(nr, panel, job_info(job).exitval, 0, false))
  endif
enddef

def JobEnded(nr: number, panel: string, status: number, waited: number, settled: bool)
  try
    if !bufexists(nr) || winbufnr(get(win_ids, panel, -1)) != nr && get(tabs, 0, -1) != nr
      return
    endif
    # The text of the terminal is in the buffer when it is finished.
    if term_getstatus(nr) !~ 'finished' && waited < 40
      timer_start(50, (_) => JobEnded(nr, panel, status, waited + 1, false))
      return
    endif
    # The terminal may not have taken in the last of the output yet, that is
    # shown to say why the Agent ended.
    if panel == 'main' && !settled
      timer_start(150, (_) => JobEnded(nr, panel, status, waited, true))
      return
    endif
    if panel == 'term'
      RestartTerminal(nr, status)
    else
      AgentEnded(nr, status)
    endif
  catch
  endtry
enddef

# The last line that a terminal shows, to say why a job ended.
def LastOutputLine(nr: number): string
  # The screen of the terminal: the buffer has no text yet when the job ended.
  var rows = get(term_getsize(nr), 0, 0)
  for r in range(rows, 1, -1)
    var s = trim(term_getline(nr, r))
    if s != ''
      return s
    endif
  endfor
  for l in reverse(getbufline(nr, 1, '$'))
    var s = trim(l)
    if s != ''
      return s
    endif
  endfor
  return ''
enddef

def RestartTerminal(nr: number, status: number)
  if winbufnr(win_ids.term) != nr
    return
  endif
  if reltimefloat(reltime(term_started)) * 1000 < TERM_MIN_LIFETIME
    echohl WarningMsg
    echomsg 'aVim: the shell of the Built-In Terminal ended right after it started (exit status ' .. status .. ')'
    echohl None
    return
  endif
  var from = win_getid()
  win_gotoid(win_ids.term)
  var new = term_start([&shell], {curwin: true})
  if new != 0
    term_started = reltime()
    setlocal winfixheight
    setwinvar(win_ids.term, '&statusline', '%=%{%avim#ModeLabel()%}')
    tnoremap <buffer> <Esc> <C-\><C-N>
    LeaveJobMapping()
    WatchJob(new, 'term')
    execute 'silent! bwipeout! ' .. nr
  endif
  if from != win_ids.term
    win_gotoid(from)
  endif
enddef

# The Agent ended: ask for a harness again, in the same place in the tabs.
def AgentEnded(nr: number, status: number)
  if get(tabs, 0, -1) != nr
    return
  endif
  var said = LastOutputLine(nr)
  var from = win_getid()
  var shown = winbufnr(win_ids.main)
  win_gotoid(win_ids.main)
  ShowPicker()
  picker_error = 'The agent ended' .. (status != 0 ? ' (exit status ' .. status .. ')' : '')
        .. (said == '' ? '.' : ': ' .. said)
  RenderPicker()
  silent! remove(getbufvar(nr, ''), 'avim_panel')
  execute 'silent! bwipeout! ' .. nr
  # What was shown in the Main Panel stays.
  if shown != nr && bufexists(shown)
    ShowBuffer(shown)
  endif
  if from != win_ids.main
    win_gotoid(from)
  endif
  RedrawTabs()
enddef

# Shift+Escape and Ctrl+Escape leave Terminal-Job mode in the current terminal
# buffer.  Only terminals that tell Vim about the modifier can do this, the
# others send a plain <Esc>.  CTRL-] does the same everywhere, no agent harness
# uses it.  The sequences of such terminals are keys that are not used for
# anything else.
def LeaveJobMapping()
  for key in ['<S-Esc>', '<F23>', '<F24>', '<C-Esc>', '<F25>', '<F26>', '<C-]>'] + UserKeys('avim_leave_key')
    execute 'tnoremap <buffer> <silent> ' .. key .. ' <C-\><C-N>'
  endfor
enddef

def ArriveInTerminal()
  if &buftype == 'terminal'
    # A terminal may be in Terminal-Job mode, where TAB and SPACE go to the
    # job.  Always arrive in Terminal-Normal mode, like in any other window;
    # "i" or "a" then starts typing into the job.
    feedkeys("\<C-\>\<C-N>", 'n')
  endif
enddef

export def Goto(name: string)
  ResumeTerminal()
  win_gotoid(win_ids[name])
  ArriveInTerminal()
enddef

# Show "view" in the left panel and go there.
export def GotoView(view: string)
  ShowView(view)
  Goto('diff')
enddef

# Show "view" ("diff" or "files") in the left panel, without moving the
# cursor.
def ShowView(view: string)
  var win = win_ids.diff
  if winbufnr(win) == left_bufs[view]
    return
  endif
  # remember where the cursor was in the view that goes away
  for v in VIEWS
    if winbufnr(win) == left_bufs[v]
      cursor_key[v] = ItemKey(get(view_items[v], string(line('.', win)), {}))
    endif
  endfor
  win_execute(win, 'buffer ' .. left_bufs[view])
  # Window options are restored from when the buffer was last in the window.
  setwinvar(win, '&statusline', LEFT_STATUSLINE)
  RedrawView(view)
  var lnum = FindKey(view, cursor_key[view])
  if lnum > 0
    win_execute(win, 'cursor(' .. lnum .. ', 1)')
  endif
  MarkCursorLine()
enddef

# Go to the next (or previous, with a negative "step") panel.
export def Cycle(step: number = 1)
  var cur = -1
  var curid = win_getid()
  for i in range(len(PANELS))
    if get(win_ids, PANELS[i], -1) == curid
      cur = i
      break
    endif
  endfor
  if cur == -1
    # not in a panel (e.g. a help window): go to the Main Panel
    Goto('main')
    return
  endif
  var n = len(PANELS)
  Goto(PANELS[((cur + step) % n + n) % n])
enddef

# The keys the user chose with a variable, as a list.  The variable is a key
# notation like '<C-g>' or a List of them, so that a key can be used that the
# terminal does send, whatever the terminal is.
def UserKeys(name: string): list<string>
  var value = get(g:, name, [])
  if type(value) == v:t_string
    value = value == '' ? [] : [value]
  endif
  if type(value) != v:t_list
    return []
  endif
  return filter(copy(value), (_, k) => type(k) == v:t_string && k != '')
enddef

def SetupMappings()
  # The Commit Dialog.  Most terminals send Ctrl+Shift+C as a plain Ctrl+C,
  # the ones that tell the difference send one of these sequences, they are
  # keys that are not used for anything else.  <Space>c works everywhere.
  execute "set <F20>=\<Esc>[99;6u"
  execute "set <F21>=\<Esc>[27;6;99~"
  execute "set <F22>=\<Esc>[27;6;67~"
  # Shift+Escape, see LeaveJobMapping().
  execute "set <F23>=\<Esc>[27;2u"
  execute "set <F24>=\<Esc>[27;2;27~"
  # Ctrl+Escape, the same.
  execute "set <F25>=\<Esc>[27;5u"
  execute "set <F26>=\<Esc>[27;5;27~"
  # Not <C-S-C>: Vim makes that the same key as CTRL-C, which must not open
  # the dialog.
  for key in ['<F20>', '<F21>', '<F22>'] + UserKeys('avim_commit_key')
    execute 'nnoremap <silent> ' .. key .. ' <ScriptCmd>avim#commit#Open()<CR>'
    execute 'tnoremap <silent> ' .. key .. ' <ScriptCmd>avim#commit#Open()<CR>'
  endfor
  nnoremap <silent> <Space>c <ScriptCmd>avim#commit#Open()<CR>
  nnoremap <silent> <Tab> <ScriptCmd>Cycle()<CR>
  nnoremap <silent> <S-Tab> <ScriptCmd>NextTab()<CR>
  nnoremap <silent> <Space>d <ScriptCmd>GotoView('diff')<CR>
  nnoremap <silent> <Space>f <ScriptCmd>GotoView('files')<CR>
  nnoremap <silent> <Space>t <ScriptCmd>Goto('term')<CR>
  nnoremap <silent> <Space>m <ScriptCmd>Goto('main')<CR>
enddef

def SetupAutocmds()
  current_mode = mode()
  augroup avim
    autocmd!
    autocmd ColorScheme * SetupHighlight()
    autocmd FocusGained * Refresh() | RedrawView('files')
    autocmd VimResized,WinResized * OnResized()
    autocmd WinEnter * if get(w:, 'avim_panel', '') == 'diff' | Refresh() | RedrawView('files') | MarkCursorLine(true) | endif
    autocmd WinLeave * if get(w:, 'avim_panel', '') == 'diff' | MarkCursorLine(false) | endif
    autocmd CursorMoved * if get(w:, 'avim_panel', '') == 'diff' | MarkCursorLine(true) | endif
    autocmd BufWinEnter * OnBufWinEnter()
    autocmd OptionSet number ForceNumber()
    autocmd ModeChanged * OnModeChanged()
    autocmd TextChanged,InsertLeave,BufWritePost * OnTextChanged()
  augroup END
enddef

# Main Panel tabs {{{1

# The names of the tabs of the Main Panel.
export def TabLabels(): list<string>
  var labels: list<string> = []
  for nr in LiveTabs()
    var label = nr == tabs[0] ? 'Agent' : fnamemodify(bufname(nr), ':t')
    if label == ''
      label = '[No Name]'
    endif
    # A terminal is always 'modified'.
    if nr != tabs[0] && getbufvar(nr, '&modified')
      label ..= ' +'
    endif
    add(labels, label)
  endfor
  return labels
enddef

# Draw the tabs in the window above the Main Panel.
def RedrawTabs()
  if !has_key(win_ids, 'tabs') || win_id2win(win_ids.tabs) == 0
    return
  endif
  var info = getwininfo(win_ids.tabs)[0]
  var cur = winbufnr(win_ids.main)
  var live = LiveTabs()
  var labels = TabLabels()
  var line = ''
  var props: list<dict<any>> = []
  for i in range(len(live))
    var text = ' ' .. labels[i] .. ' '
    add(props, {col: strlen(line) + 1, length: strlen(text),
          type: live[i] == cur ? 'AvimTabActive' : 'AvimTab'})
    line ..= text
  endfor
  # the rest of the line
  var fill = repeat(' ', max([1, info.width - strdisplaywidth(line)]))
  add(props, {col: strlen(line) + 1, length: strlen(fill), type: 'AvimTabFill'})
  line ..= fill

  var buf = info.bufnr
  setbufvar(buf, '&modifiable', true)
  setbufline(buf, 1, line)
  prop_clear(1, 1, {bufnr: buf})
  for p in props
    prop_add(1, p.col, {bufnr: buf, length: p.length, type: p.type})
  endfor
  setbufvar(buf, '&modifiable', false)
enddef

# The tabs that still have a buffer.  The Agent is always there.
def LiveTabs(): list<number>
  return filter(copy(tabs), (i, nr) => i == 0 || (bufexists(nr) && buflisted(nr)))
enddef

# Show buffer "nr" in the Main Panel, without moving the cursor.
def ShowBuffer(nr: number)
  if winbufnr(win_ids.main) == nr
    return
  endif
  var inmain = win_getid() == win_ids.main
  if inmain
    ResumeTerminal()
  endif
  win_execute(win_ids.main, 'hide buffer ' .. nr)
  if inmain
    ArriveInTerminal()
  endif
  RedrawTabs()
enddef

# Go to the next (or previous, with a negative "step") tab of the Main Panel.
export def NextTab(step: number = 1)
  var live = LiveTabs()
  var n = len(live)
  var idx = max([0, index(live, winbufnr(win_ids.main))])
  ShowBuffer(live[((idx + step) % n + n) % n])
enddef

# Close the tab that is shown in the Main Panel: the file is no longer open.
# The Agent cannot be closed.  A file with changes that are not written is not
# closed either, so that they cannot get lost by accident.  The panels stay.
export def CloseTab()
  var nr = winbufnr(win_ids.main)
  var live = LiveTabs()
  var idx = index(live, nr)
  if idx < 1
    return
  endif
  if getbufvar(nr, '&modified')
    echohl ErrorMsg
    echomsg 'aVim: ' .. fnamemodify(bufname(nr), ':t')
          .. ' has changes that are not written, write it first or use :bdelete!'
    echohl None
    return
  endif
  # Show the tab on the left of it, then the file can go.
  ShowBuffer(live[idx - 1])
  filter(tabs, (_, n) => n != nr)
  execute 'bdelete ' .. nr
  RedrawTabs()
enddef

# Open "path" as a tab in the Main Panel and go there.
export def OpenFile(path: string)
  win_execute(win_ids.main, 'hide edit ' .. fnameescape(path))
  Goto('main')
enddef

# The item on the cursor line of the explorer (empty when there is none).
def CursorItem(): dict<any>
  return get(view_items[b:avim_view], string(line('.')), {})
enddef

def ItemKey(item: dict<any>): string
  return empty(item) ? '' : item.kind .. ':' .. item.path
enddef

# The line of the item with "key" in "view", zero when it is not there.
def FindKey(view: string, key: string): number
  if key != ''
    for [lnum, item] in items(view_items[view])
      if ItemKey(item) == key
        return str2nr(lnum)
      endif
    endfor
  endif
  return 0
enddef

# <CR> and <Space> in an explorer: open the file, or open or close the
# directory.
def Activate()
  var item = CursorItem()
  if empty(item)
    return
  endif
  if item.kind == 'dir'
    ToggleDir(b:avim_view, item.path)
    return
  endif
  if get(item, 'letter', '') == 'D'
    echohl WarningMsg
    echomsg 'aVim: ' .. item.path .. ' was deleted'
    echohl None
    return
  endif
  var root = b:avim_view == 'diff' && git_root != '' ? git_root : getcwd()
  OpenFile(root .. '/' .. item.path)
enddef

def ToggleDir(view: string, path: string)
  if get(open_dirs[view], path, false)
    remove(open_dirs[view], path)
  else
    open_dirs[view][path] = true
  endif
  RedrawView(view)
enddef

# <Right> and "l" open the directory on the cursor line, <Left> and "h" close
# it.  Where there is nothing to close, <Left> goes to the directory that has
# the item.
def SetDir(open: bool)
  var view = b:avim_view
  var item = CursorItem()
  if empty(item)
    return
  endif
  var isopen = get(open_dirs[view], item.path, false)
  if item.kind == 'dir' && isopen != open
    ToggleDir(view, item.path)
  elseif !open
    var lnum = FindKey(view, 'dir:' .. fnamemodify(item.path, ':h'))
    if lnum > 0
      cursor(lnum, 1)
    endif
  endif
enddef

# Called when a buffer is displayed in a window.
def OnBufWinEnter()
  if starting_agent
    return
  endif
  ForceNumber()
  if win_getid() != get(win_ids, 'main', -1)
    return
  endif
  # Window options are reset when another buffer comes into the window.
  setlocal statusline=%=
  if &buftype != ''
    RedrawTabs()
    return
  endif

  var nr = bufnr()
  if index(tabs, nr) == -1
    add(tabs, nr)
  endif
  setlocal signcolumn=no
  # Shift and an arrow key go to the next or previous change.  <Space> is for
  # the panels.
  nnoremap <buffer> <silent> <S-Down> <ScriptCmd>JumpDiff(1)<CR>
  nnoremap <buffer> <silent> <S-Right> <ScriptCmd>JumpDiff(1)<CR>
  nnoremap <buffer> <silent> <S-Up> <ScriptCmd>JumpDiff(-1)<CR>
  nnoremap <buffer> <silent> <S-Left> <ScriptCmd>JumpDiff(-1)<CR>
  # "X" (Shift and x) closes the file.  This replaces the Vim meaning, deleting
  # the character before the cursor, "dh" does that.
  nnoremap <buffer> <silent> X <ScriptCmd>CloseTab()<CR>
  LoadHead(nr)
  RedrawTabs()
enddef

# Every file has line numbers, always.
def ForceNumber()
  if &buftype == '' && !&number
    setlocal number
  endif
enddef

# Inline diffs {{{1

# Get the text of the file in HEAD, then show how the buffer differs.
def LoadHead(nr: number)
  var name = fnamemodify(bufname(nr), ':p')
  var prefix = git_root .. '/'
  if git_root == '' || bufname(nr) == '' || stridx(name, prefix) != 0
    ClearMarks(nr)
    return
  endif
  var rel = strpart(name, len(prefix))
  RunGit(['show', 'HEAD:' .. rel], (head: list<string>) => {
    if bufexists(nr)
      # Not in HEAD (a new file): everything is added.
      if getbufvar(nr, '&fileformat') == 'dos'
        map(head, (_, l) => substitute(l, '\r$', '', ''))
      endif
      setbufvar(nr, 'avim_head', head)
      MarkDiffs(nr)
    endif
  }, git_root)
enddef

def ReloadHeads()
  for nr in LiveTabs()[1 : ]
    LoadHead(nr)
  endfor
enddef

def ClearMarks(nr: number)
  sign_unplace('avim', {buffer: nr})
  prop_remove({type: 'AvimDelLine', bufnr: nr, all: true})
  setbufvar(nr, 'avim_hunks', [])
enddef

def ExpandTabs(text: string, ts: number): string
  var s = text
  while s =~ "\t"
    var idx = stridx(s, "\t")
    var col = strdisplaywidth(strpart(s, 0, idx))
    s = strpart(s, 0, idx) .. repeat(' ', ts - col % ts) .. strpart(s, idx + 1)
  endwhile
  return s
enddef

# Show the difference between HEAD and the buffer: lines that were removed in
# red above the lines that were added, in green.
def MarkDiffs(nr: number)
  var head = getbufvar(nr, 'avim_head', v:none)
  if !bufloaded(nr) || type(head) != v:t_list
    return
  endif
  var lines = getbufline(nr, 1, '$')
  var hunks = diff(head, lines, {output: 'indices'})
  var info = getwininfo(win_ids.main)[0]
  var width = info.width - info.textoff - 2
  var ts = getbufvar(nr, '&tabstop')

  ClearMarks(nr)
  var signs: list<dict<any>> = []
  var starts: list<number> = []
  for h in hunks
    var first = h.to_idx + 1
    add(starts, min([first, len(lines)]))
    for lnum in range(first, h.to_idx + h.to_count)
      add(signs, {group: 'avim', name: 'AvimAdd', buffer: nr, lnum: lnum})
    endfor
    # Lines that were removed.  When they were at the end of the file they go
    # below the last line.
    var below = first > len(lines)
    for i in range(h.from_count)
      var text = '- ' .. ExpandTabs(head[h.from_idx + i], ts)
      text ..= repeat(' ', max([0, width - strdisplaywidth(text)]))
      prop_add(below ? len(lines) : first, 0, {
        bufnr: nr,
        type: 'AvimDelLine',
        text: text,
        text_align: below ? 'below' : 'above',
      })
    endfor
  endfor
  sign_placelist(signs)
  setbufvar(nr, 'avim_hunks', starts)
  # Adding properties changes b:changedtick, remember it to not do this again.
  setbufvar(nr, 'avim_tick', getbufvar(nr, 'changedtick'))
enddef

def OnTextChanged()
  var nr = bufnr()
  if index(tabs, nr) > 0 && getbufvar(nr, 'avim_tick', -1) != b:changedtick
    MarkDiffs(nr)
  endif
  # the tab shows whether the buffer was modified
  RedrawTabs()
enddef

def OnResized()
  RenderPicker()
  RedrawView('diff')
  RedrawView('files')
  RedrawTabs()
  # The removed lines are as wide as the window.
  for nr in LiveTabs()[1 : ]
    MarkDiffs(nr)
  endfor
enddef

# Go to the first line of the next (or previous, with a negative "dir") change.
def JumpDiff(dir: number)
  var starts: list<number> = get(b:, 'avim_hunks', [])
  var target = 0
  if dir > 0
    for s in starts
      if s > line('.')
        target = s
        break
      endif
    endfor
  else
    for s in reverse(copy(starts))
      if s < line('.')
        target = s
        break
      endif
    endfor
  endif
  if target == 0
    echohl WarningMsg
    echomsg empty(starts) ? 'aVim: no changes in this file'
          : dir > 0 ? 'aVim: no more changes below' : 'aVim: no more changes above'
    echohl None
    return
  endif
  cursor(target, 1)
  normal! zz
enddef

# Colors {{{1

def SetupHighlight()
  # Text of the Diff Explorer.  "default" so that a color scheme can override.
  highlight default AvimTitle   ctermfg=10  guifg=#33ff33 cterm=bold gui=bold
  highlight default AvimBranch  ctermfg=176 guifg=#c678dd
  highlight default AvimSection ctermfg=75  guifg=#61afef cterm=bold gui=bold
  highlight default AvimCount   ctermfg=252 ctermbg=238 guifg=#abb2bf guibg=#3e4451
  highlight default link AvimName Normal
  highlight default AvimDir     ctermfg=244 guifg=#7f848e
  highlight default AvimAdd     ctermfg=114 guifg=#98c379
  highlight default AvimDel     ctermfg=204 guifg=#e06c75
  highlight default AvimMod     ctermfg=180 guifg=#e5c07b
  highlight default AvimNew     ctermfg=73  guifg=#56b6c2
  highlight default AvimOther   ctermfg=176 guifg=#c678dd
  highlight default AvimDirIcon  ctermfg=75  guifg=#61afef
  highlight default AvimFileIcon ctermfg=114 guifg=#98c379
  # The line with the cursor in the explorers: the green of the ribbon.  The
  # one for when the cursor is in another panel is dim.
  highlight default AvimSelected   ctermfg=16 ctermbg=10 guifg=#04200a guibg=#33ff33 cterm=bold gui=bold
  highlight default AvimSelectedNC ctermbg=22 guibg=#14501a

  # Main Panel tabs and the inline diffs.
  highlight default AvimTab       ctermfg=245 ctermbg=235 guifg=#9a9a9a guibg=#1e1e1e
  highlight default AvimTabActive ctermfg=10  ctermbg=238 guifg=#33ff33 guibg=#303030 cterm=bold gui=bold
  highlight default AvimTabFill   ctermfg=245 ctermbg=235 guifg=#9a9a9a guibg=#1e1e1e
  highlight default AvimDiffAdd   ctermbg=22  guibg=#0f3320
  highlight default AvimDiffDel   ctermfg=217 ctermbg=52  guifg=#ffb3b8 guibg=#4a1519

  # The label with the mode, in the bottom right corner.
  highlight default AvimModeStandard ctermfg=10  guifg=#33ff33 cterm=bold gui=bold
  highlight default AvimModeInput    ctermfg=196 guifg=#ff2b2b cterm=bold gui=bold
  highlight default AvimModeSelect   ctermfg=33  guifg=#2b7bff cterm=bold gui=bold

  # The green ribbon at the top.
  highlight default AvimRibbon ctermfg=16 ctermbg=10 guifg=#04200a guibg=#33ff33 cterm=bold gui=bold

  # Slim "terminal green" borders, the same green as the ribbon.  Not
  # "default": this is the aVim look, also after ":colorscheme".
  highlight StatusLine       ctermfg=10 ctermbg=NONE cterm=NONE guifg=#33ff33 guibg=NONE gui=NONE
  highlight StatusLineTerm   ctermfg=10 ctermbg=NONE cterm=NONE guifg=#33ff33 guibg=NONE gui=NONE
  highlight StatusLineNC     ctermfg=10 ctermbg=NONE cterm=NONE guifg=#33ff33 guibg=NONE gui=NONE
  highlight StatusLineTermNC ctermfg=10 ctermbg=NONE cterm=NONE guifg=#33ff33 guibg=NONE gui=NONE
  highlight VertSplit        ctermfg=10 ctermbg=NONE cterm=NONE guifg=#33ff33 guibg=NONE gui=NONE
  highlight TabLine          ctermfg=16 ctermbg=10 cterm=bold guifg=#04200a guibg=#33ff33 gui=bold
  highlight TabLineSel       ctermfg=16 ctermbg=10 cterm=bold guifg=#04200a guibg=#33ff33 gui=bold
  highlight TabLineFill      ctermfg=16 ctermbg=10 cterm=bold guifg=#04200a guibg=#33ff33 gui=bold
enddef

def SetupBorders()
  var hbar = &encoding == 'utf-8' ? '─' : '-'
  var vbar = &encoding == 'utf-8' ? '│' : '|'
  &fillchars = 'stl:' .. hbar .. ',stlnc:' .. hbar .. ',vert:' .. vbar
  &laststatus = 2

  # The ribbon: a tab page line that is always there.
  &showtabline = 2
  &tabline = '%#AvimRibbon# aVim %#AvimRibbon#%='

  for type in PROP_TYPES
    if empty(prop_type_get(type))
      prop_type_add(type, {highlight: type})
    endif
  endfor
  # Priority over the other text properties, to change their colors.
  for type in ['AvimSelected', 'AvimSelectedNC']
    if empty(prop_type_get(type))
      prop_type_add(type, {highlight: type, priority: 100})
    endif
  endfor
  if empty(prop_type_get('AvimDelLine'))
    prop_type_add('AvimDelLine', {highlight: 'AvimDiffDel'})
  endif
  # Added lines: the whole line is green.  No text in the sign column and no
  # color for the line number, these would be drawn next to the removed lines
  # that are above the line.
  sign_define('AvimAdd', {linehl: 'AvimDiffAdd'})
enddef

# Update the explorers after git was used by the Commit Dialog.
export def AfterGit()
  Refresh()
  RedrawView('files')
enddef

# The name of the mode for the label in the bottom right corner, and its
# highlight group:
#   Standard Mode  moving around, the panels, commands (Normal mode,
#                  Terminal-Normal mode, the command line)
#   Input Mode     typing text: Insert and Replace mode, and Terminal-Job
#                  mode, where the keys go to the agent or the shell
#   Select Mode    Visual mode and Select mode
export def ModeName(m: string = mode()): list<string>
  if m =~# '^[iRt]'
    return ['Input Mode', 'AvimModeInput']
  elseif m =~# "^[vVsS\<C-V>\<C-S>]"
    return ['Select Mode', 'AvimModeSelect']
  endif
  return ['Standard Mode', 'AvimModeStandard']
enddef

# The mode that was entered last.  mode() cannot be used in the 'statusline':
# it is evaluated for the window that is drawn, and in the window of a
# terminal mode() says Terminal-Job mode, whatever the mode really is.
var current_mode = 'n'

def OnModeChanged()
  current_mode = get(v:event, 'new_mode', mode())
  redrawstatus!
enddef

# The 'statusline' text for the label, with the border around it.  "m" is for
# testing, it is the mode in mode() format.
export def ModeLabel(m: string = ''): string
  var bar = &encoding == 'utf-8' ? '──' : '--'
  var [name, group] = ModeName(m == '' ? current_mode : m)
  return '%#' .. group .. '# ' .. name .. ' %#StatusLine#' .. bar
enddef

# The 'statusline' of the Diff Explorer: the border with the branch.
export def BranchLine(): string
  var bar = &encoding == 'utf-8' ? '──' : '--'
  var branch = get(last_data, 'branch', '')
  if branch == ''
    return bar
  endif
  return bar .. ' %#AvimBranch#* ' .. substitute(branch, '%', '%%', 'g') .. '%* '
enddef

# Diff Explorer {{{1

# Update the Diff Explorer from "git status" and "git diff --numstat".
export def Refresh()
  # A run that was never answered is given up on, see RunGit().
  if git_busy && reltimefloat(reltime(git_started)) * 1000 < 2 * GIT_TIMEOUT
    return
  endif
  git_busy = true
  git_started = reltime()
  if !RunGit(['status', '--porcelain=v1', '--branch', '--untracked-files=all',
        '--no-renames'], OnStatus)
    git_busy = false
    Show({error: 'git not found'})
  endif
enddef

def OnStatus(status: list<string>)
  if empty(status)
    # No "## branch" header: not a git repository (or no git).
    git_busy = false
    git_root = ''
    Show({error: 'Not a git repository'})
    return
  endif
  # Fails in a repository without commits, then there are no counts.
  if !RunGit(['diff', 'HEAD', '--numstat', '--no-renames'],
        (numstat: list<string>) => OnNumstat(status, numstat))
    OnNumstat(status, [])
  endif
enddef

def OnNumstat(status: list<string>, numstat: list<string>)
  var data = ParseGit(status, numstat)
  if git_root != '' && git_root_cwd == getcwd()
    git_busy = false
    Show(data)
    return
  endif
  # Need the top directory to find the files, once for each directory.
  if !RunGit(['rev-parse', '--show-toplevel'], (out: list<string>) => {
    git_busy = false
    git_root = empty(out) ? '' : out[0]
    git_root_cwd = getcwd()
    Show(data)
  })
    git_busy = false
    Show(data)
  endif
enddef

# Run git and invoke "Done" with the lines of its output.  Return FALSE when git
# cannot be started.
def RunGit(args: list<string>, Done: func(list<string>), root: string = ''): bool
  var out: list<string> = []
  var cmd = ['git', '--no-optional-locks', '-c', 'core.quotepath=false']
  if root != ''
    extend(cmd, ['-C', root])
  endif
  var timer = 0
  try
    var job = job_start(cmd + args, {
      in_io: 'null',
      err_io: 'null',
      out_cb: (ch, msg) => {
        add(out, msg)
      },
      close_cb: (ch) => {
        if timer != 0
          timer_stop(timer)
        endif
        try
          Done(out)
        catch
          # Nothing waits for git when the callback failed.
          git_busy = false
        endtry
      },
    })
    # Stopping the job makes the channel close, then close_cb runs.
    timer = timer_start(GIT_TIMEOUT, (_) => {
      timer = 0
      if job_status(job) == 'run'
        job_stop(job)
      endif
    })
  catch
    return false
  endtry
  return true
enddef

# git quotes a name that has a control character, a quote or a backslash.
def Unquote(path: string): string
  if path[0] == '"'
    return substitute(path[1 : -2], '\\\(["\\tn]\)',
          (m) => get({t: "\t", n: "\n"}, m[1], m[1]), 'g')
  endif
  return path
enddef

export def ParseGit(status: list<string>, numstat: list<string>): dict<any>
  var counts: dict<list<string>> = {}
  for l in numstat
    var f = split(l, "\t")
    if len(f) >= 3
      counts[Unquote(join(f[2 : ], "\t"))] = [f[0], f[1]]
    endif
  endfor

  var data = {branch: '', tracked: [], untracked: []}
  for l in status
    if l =~ '^## '
      data.branch = substitute(l[3 : ], '\(\.\.\.\| \[\).*', '', '')
      data.branch = substitute(data.branch, '^No commits yet on ', '', '')
      continue
    endif
    if len(l) < 4
      continue
    endif
    var x = l[0]
    var y = l[1]
    var path = Unquote(l[3 : ])
    if x == '?' && y == '?'
      add(data.untracked, {path: path, letter: '?', counts: []})
    elseif x != '!'
      var letter = y
      if x == 'A'
        letter = 'A'
      elseif x == 'D' || y == 'D'
        letter = 'D'
      elseif y == ' '
        letter = x
      endif
      add(data.tracked, {path: path, letter: letter, counts: get(counts, path, [])})
    endif
  endfor
  return data
enddef

def SegWidth(segs: list<list<string>>): number
  var w = 0
  for s in segs
    w += strdisplaywidth(s[0])
  endfor
  return w
enddef

# Shorten "text" to at most "maxw" cells, ending in an ellipsis.
def Fit(text: string, maxw: number): string
  if maxw <= 0
    return ''
  endif
  var ell = &encoding == 'utf-8' ? '…' : '>'
  var s = text
  if strdisplaywidth(s) <= maxw
    return s
  endif
  while s != '' && strdisplaywidth(s) > maxw - 1
    s = strcharpart(s, 0, strchars(s) - 1)
  endwhile
  return s .. ell
enddef

# Make a line of "left" segments, then "right" segments aligned to the right
# edge.  A segment is [text, text property type].  Returns [line, props].
def Row(left_in: list<list<string>>, right: list<list<string>>, width: number): list<any>
  var left = deepcopy(left_in)
  var maxw = width - 1 - SegWidth(right) - (empty(right) ? 0 : 1)
  var total = SegWidth(left)
  while total > maxw && !empty(left)
    var last = left[-1]
    var w = strdisplaywidth(last[0])
    if w <= total - maxw
      remove(left, -1)
      total -= w
    else
      last[0] = Fit(last[0], w - (total - maxw))
      break
    endif
  endwhile
  var segs = left
  if !empty(right)
    add(segs, [repeat(' ', max([1, width - 1 - SegWidth(left) - SegWidth(right)])), ''])
    extend(segs, right)
  endif

  var line = ''
  var props: list<dict<any>> = []
  for [text, type] in segs
    if type != '' && text != ''
      add(props, {col: strlen(line) + 1, length: strlen(text), type: type})
    endif
    line ..= text
  endfor
  return [line, props]
enddef

# The icons in front of the names.  Nerd Font icons, that is what most
# terminals for developers use.  With 'plain' there are markers for the
# directories that work in any font.
def Icons(): dict<string>
  if get(g:, 'avim_icons', 'nerd') == 'plain'
    if &encoding == 'utf-8'
      return {dir: '▸', open: '▾', file: ' '}
    endif
    return {dir: '+', open: '-', file: ' '}
  endif
  # nf-fa-folder, nf-fa-folder_open, nf-fa-file_text
  return {dir: "\uf07b", open: "\uf07c", file: "\uf15c"}
enddef

# A line for a file in the tree, indented by "depth" levels.
def FileRow(e: dict<any>, depth: number, width: number): list<any>
  var item = e.item
  var type = {M: 'AvimMod', A: 'AvimAdd', D: 'AvimDel', '?': 'AvimNew'}
  var left: list<list<string>> = [
    [' ' .. repeat(' ', depth), ''],
    [Icons().file .. ' ', 'AvimFileIcon'],
  ]
  if item.letter != ''
    extend(left, [[item.letter, get(type, item.letter, 'AvimOther')], [' ', '']])
  endif
  add(left, [e.name, 'AvimName'])
  var right: list<list<string>> = []
  if !empty(item.counts)
    if item.counts[0] == '-'
      right = [['bin', 'AvimDir']]
    else
      right = [['+' .. item.counts[0], 'AvimAdd'], [' ', ''],
            ['-' .. item.counts[1], 'AvimDel']]
    endif
  endif
  return Row(left, right, width)
enddef

# Add the lines for what is in directory "dir" to "rows".  A directory that
# is open has what is in it below it, one level at a time, indented by a space.  What a
# directory is shows in its icon and in its color.  "Children" returns the
# entries of a directory, each is a Dictionary with "name", "path", "isdir",
# "count" (-1 when unknown) and for a file also "item".
def TreeRows(rows: list<list<any>>, Children: func(string): list<dict<any>>,
      open: dict<bool>, dir: string, depth: number, width: number)
  var icons = Icons()
  for e in Children(dir)
    if !e.isdir
      add(rows, add(FileRow(e, depth, width), extend(copy(e.item), {kind: 'file'})))
      continue
    endif
    var isopen = get(open, e.path, false)
    var right: list<list<string>> = []
    if e.count >= 0
      right = [[' ' .. e.count .. ' ', 'AvimCount']]
    endif
    var left: list<list<string>> = [[' ' .. repeat(' ', depth), ''],
          [(isopen ? icons.open : icons.dir) .. ' ', 'AvimDirIcon'],
          [e.name, 'AvimSection']]
    add(rows, add(Row(left, right, width), {kind: 'dir', path: e.path}))
    if isopen
      TreeRows(rows, Children, open, e.path, depth + 1, width)
    endif
  endfor
enddef

# The directories of the changed files in "items", with what is in each: {dir:
# {dirs: [names], files: [items], count: number of changed files below}}.  The
# top directory is ''.
def BuildTree(items: list<dict<any>>): dict<dict<any>>
  var nodes: dict<dict<any>> = {'': {dirs: [], files: [], count: 0}}
  for item in items
    var dir = ''
    for name in split(item.path, '/')[ : -2]
      var child = dir == '' ? name : dir .. '/' .. name
      if !has_key(nodes, child)
        nodes[child] = {dirs: [], files: [], count: 0}
        add(nodes[dir].dirs, name)
      endif
      nodes[child].count += 1
      dir = child
    endfor
    add(nodes[dir].files, item)
  endfor
  return nodes
enddef

# The directories first, then the files, each sorted by name.
def DiffChildren(nodes: dict<dict<any>>, dir: string): list<dict<any>>
  var node = nodes[dir]
  var out: list<dict<any>> = []
  for name in sort(copy(node.dirs), 'i')
    var path = dir == '' ? name : dir .. '/' .. name
    add(out, {name: name, path: path, isdir: true, count: nodes[path].count})
  endfor
  var files = sort(copy(node.files),
        (a, b) => a.path ==? b.path ? 0 : a.path <? b.path ? -1 : 1)
  for item in files
    add(out, {name: fnamemodify(item.path, ':t'), path: item.path, isdir: false,
          count: -1, item: item})
  endfor
  return out
enddef

# The same for the File Explorer, from what is on the disk.  Hidden files are
# shown, the ".git" directory is not.
def FileChildren(dir: string): list<dict<any>>
  var base = getcwd() .. (dir == '' ? '' : '/' .. dir)
  var dirs: list<dict<any>> = []
  var files: list<dict<any>> = []
  for name in sort(readdir(base), 'i')
    var path = dir == '' ? name : dir .. '/' .. name
    if isdirectory(base .. '/' .. name)
      if name != '.git'
        add(dirs, {name: name, path: path, isdir: true, count: -1})
      endif
    else
      add(files, {name: name, path: path, isdir: false, count: -1,
            item: {path: path, letter: '', counts: []}})
    endif
  endfor
  return dirs + files
enddef

# Make lines, text properties and items from rows.  Returns [lines, text
# properties, items], "items" is a Dictionary with the item on each line that
# has one.  The lines are as wide as the window, so that the line with the
# cursor can be lit over the whole width.
def Flatten(rows: list<list<any>>, width: number): list<any>
  var lines: list<string> = []
  var props: list<dict<any>> = []
  var items: dict<dict<any>> = {}
  for r in rows
    add(lines, r[0] .. repeat(' ', max([0, width - strdisplaywidth(r[0])])))
    for p in r[1]
      add(props, extend({lnum: len(lines)}, p))
    endfor
    if len(r) > 2
      items[string(len(lines))] = r[2]
    endif
  endfor
  return [lines, props, items]
enddef

# The lines of the Diff Explorer: the changed files in a tree.
def RenderDiff(data: dict<any>, width: number): list<any>
  var rows: list<list<any>> = []
  if has_key(data, 'error')
    add(rows, Row([[' Diff Explorer', 'AvimTitle']], [], width))
    add(rows, ['', []])
    add(rows, Row([[' ' .. data.error, 'AvimDir']], [], width))
  else
    var changes = data.tracked + data.untracked
    add(rows, Row([[' Diff Explorer', 'AvimTitle'], [' (' .. len(changes) .. ')', 'AvimDir']],
          [], width))
    add(rows, ['', []])
    if empty(changes)
      add(rows, Row([[' Working tree clean', 'AvimDir']], [], width))
    else
      var nodes = BuildTree(changes)
      TreeRows(rows, (d) => DiffChildren(nodes, d), open_dirs.diff, '', 0, width)
    endif
  endif
  return Flatten(rows, width)
enddef

# The lines of the File Explorer: the files in the current directory.
def RenderFiles(width: number): list<any>
  var rows: list<list<any>> = []
  add(rows, Row([[' File Explorer', 'AvimTitle'], [' (' .. fnamemodify(getcwd(), ':t') .. ')', 'AvimDir']],
        [], width))
  add(rows, ['', []])
  var before = len(rows)
  TreeRows(rows, FileChildren, open_dirs.files, '', 0, width)
  if len(rows) == before
    add(rows, Row([[' (empty)', 'AvimDir']], [], width))
  endif
  return Flatten(rows, width)
enddef

def Show(data: dict<any>)
  var changed = data != last_data
  last_data = data
  RedrawView('diff')
  # the branch is in the status line
  redrawstatus!
  if changed
    # HEAD may have changed
    ReloadHeads()
  endif
enddef

# Light up the line with the cursor in the left panel, over its whole width, in
# the green of the ribbon.  When the cursor is in another panel the line is
# marked in a dim green.  This is done with a text property, 'cursorline' would
# use the CursorLine color of every window.
def MarkCursorLine(focused: bool = win_getid() == get(win_ids, 'diff', -1))
  var win = get(win_ids, 'diff', -1)
  if win == -1 || win_id2win(win) == 0
    return
  endif
  var buf = winbufnr(win)
  if index(values(left_bufs), buf) == -1
    return
  endif
  var lnum = line('.', win)
  var text = get(getbufline(buf, lnum), 0, '')
  setbufvar(buf, '&modifiable', true)
  for type in ['AvimSelected', 'AvimSelectedNC']
    prop_remove({type: type, bufnr: buf, all: true})
  endfor
  if text != ''
    prop_add(lnum, 1, {bufnr: buf, length: strlen(text),
          type: focused ? 'AvimSelected' : 'AvimSelectedNC'})
  endif
  setbufvar(buf, '&modifiable', false)
enddef

# Draw "view" in its buffer, when it is not what was drawn already.  The
# cursor stays on the same item.
def RedrawView(view: string)
  if !has_key(left_bufs, view) || win_id2win(win_ids.diff) == 0
    return
  endif
  if view == 'diff' && empty(last_data)
    return
  endif
  # The File Explorer reads the disk: not when nobody sees it.  It is drawn
  # when it is shown, see ShowView().
  if view == 'files' && winbufnr(win_ids.diff) != left_bufs.files
    return
  endif
  var info = getwininfo(win_ids.diff)[0]
  var width = info.width - info.textoff
  var rendered = view == 'diff' ? RenderDiff(last_data, width) : RenderFiles(width)
  if rendered == get(last_render, view, [])
    return
  endif
  last_render[view] = rendered
  var [lines, props, items] = rendered

  var buf = left_bufs[view]
  var shown = info.bufnr == buf
  var key = cursor_key[view]
  var cursor_line = 1
  if shown
    cursor_line = line('.', win_ids.diff)
    key = ItemKey(get(view_items[view], string(cursor_line), {}))
  endif
  view_items[view] = items

  setbufvar(buf, '&modifiable', true)
  setbufline(buf, 1, lines)
  var count = getbufinfo(buf)[0].linecount
  if count > len(lines)
    deletebufline(buf, len(lines) + 1, '$')
  endif
  prop_clear(1, len(lines), {bufnr: buf})
  for p in props
    prop_add(p.lnum, p.col, {bufnr: buf, length: p.length, type: p.type})
  endfor
  setbufvar(buf, '&modifiable', false)
  if shown
    var lnum = FindKey(view, key)
    win_execute(win_ids.diff, 'cursor(' .. (lnum > 0 ? lnum : min([cursor_line, len(lines)])) .. ', 1)')
    MarkCursorLine()
  else
    cursor_key[view] = key
  endif
enddef

# vim: sw=2 sts=2 et
