vim9script

# aVim: the Agentic Vim window layout
#
# Maintainer:	Luiz Parente
# Last Change:	2027 Jan 02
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
# The mode label lives in the status line of whichever panel is the bottom
# right corner: the Built-In Terminal, or the Main Panel while that is hidden.
const TERM_STATUSLINE = '%=%{%avim#ModeLabel()%}'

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
# The directory it was started for, and which run it is: what an older one still
# answers is of no use.
var git_cwd = ''
var git_run = 0
const GIT_TIMEOUT = 20000
# Top directory of the git repository, empty when unknown.
var git_root = ''
var git_root_cwd = ''
# Result of the last "git status", so that a resize can redraw it.
var last_data: dict<any> = {}

# The left panel shows one of three views, each in a buffer of its own: the Diff
# Explorer ("diff"), the File Explorer ("files") and the Session Explorer
# ("sessions").
const VIEWS = ['diff', 'files', 'sessions']
const LEFT_STATUSLINE = '%{%avim#BranchLine()%}%='
var left_bufs: dict<number> = {}
# What was drawn last, for each view.
var last_render: dict<list<any>> = {}
# The directories that are open, for each view.  Everything is closed at
# first.  A directory is its path from the top directory.
var open_dirs: dict<dict<bool>> = {diff: {}, files: {}}
# Line number (as a string) to the item on that line, for each view.  An item
# is a Dictionary with "kind" ("dir" or "file") and "path".
var view_items: dict<dict<dict<any>>> = {diff: {}, files: {}, sessions: {}}
# The item the cursor was on when the view was last left.
var cursor_key: dict<string> = {diff: '', files: '', sessions: ''}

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
  avim#settings#Start()
  SetupColors()
  CompConnect()
  start_dir = getcwd(-1)
  restoring = avim#session#Restored()
  var saved = avim#session#RestoredState()
  Setup()
  OpenArgs(args, first, pos)
  if restoring
    RestoreTabs(saved)
    restoring = false
  endif
  avim#session#Connect()
enddef

# The colors that a terminal theme cannot change: 24-bit colors where the
# terminal is known to draw them, and the "avim" color scheme, unless the
# vimrc chose a color scheme.  The groups of the panels are made by Setup().
def SetupColors()
  avim#colors#UseEnvAccent()
  avim#colors#SetupTrueColor()
  if !exists('g:colors_name')
    silent! colorscheme avim
  endif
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
  if CompOpen()
    set shortmess+=F
  endif
  SetupHighlight()
  SetupBorders()
  Layout()
  SetupMappings()
  SetupAutocmds()
  Refresh()
  RedrawView('files')
  if avim#settings#Value('terminal') == 'hidden'
    HideTerminal()
    # That arrives in the Agent in Terminal-Normal mode, starting does not.
    ResumeTerminal()
  endif
  Stop()
  refresh_timer = timer_start(2000, (_) => Tick(), {repeat: -1})
  SyncCursor()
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
  try
    avim#state#Save()
  catch
  endtry
  try
    ReportStatus()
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
  # Tests call this to put the windows back.  The cursor sequence belongs
  # to the editor again.
  if cursor_seq_saved
    &t_ve = saved_t_ve
    cursor_seq_saved = false
    standard_hid_cursor = false
    CompSend('CURSOR show')
  endif
  # A hidden terminal has no window.  Drop it here, or the next test keeps
  # the shell and a buffer that cannot be deleted.
  DropHiddenTerminal()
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
  view_items = {diff: {}, files: {}, sessions: {}}
  cursor_key = {diff: '', files: '', sessions: ''}
  tabs = []
  picker_buf = 0
  # A shell left hidden by a previous layout would keep running beside the
  # new one.
  DropHiddenTerminal()

  var left_width = max([28, min([44, &columns / 4])])
  var term_rows = max([6, &lines / 4])

  only!

  # Main Panel: takes the whole window first, the others are split off it.
  win_ids.main = win_getid()

  # Built-In Terminal: below the Main Panel only.
  # ++noclose: without it Vim tries to close the window when the shell ends,
  # which a panel does not allow.
  if CompOpen()
    execute 'belowright new'
    execute 'resize ' .. term_rows
    win_ids.term = win_getid()
    StartHelperShell()
  else
    execute 'belowright terminal ++noclose ++rows=' .. term_rows
    PlainTerminalWindow()
    win_ids.term = win_getid()
    term_buf = bufnr()
    term_hidden = false
    term_height = winheight(0)
    term_started = reltime()
    ProtectTerminalBuffer(term_buf)
    WatchJob(term_buf, 'term')
    setlocal winfixheight
    # <Esc> leaves Terminal-Job mode, where <Space> and <Tab> go to the shell,
    # to get to Standard Mode and the panel keys.  Not in the Main Panel, an
    # agent uses <Esc> itself.
    tnoremap <buffer> <Esc> <C-\><C-N>
    LeaveJobMapping()
  endif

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
  enew
  silent file Session\ Explorer
  SetupExplorerBuffer('sessions')
  left_bufs.sessions = bufnr()
  execute 'buffer ' .. left_bufs[avim#settings#Value('explorer')]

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
  setwinvar(win_ids.term, '&statusline', TERM_STATUSLINE)

  # The first tab of the Main Panel is the Agent: the harness that was chosen
  # with g:avim_harness, or the choice of one.  Not before the panel has its
  # size: Vim may wait a second to show a message when it draws the windows, and
  # the harness would draw for a larger screen until then.
  win_gotoid(win_ids.main)
  var preset = avim#settings#Value('harness')
  # A restored session does not start one: the choice is made again, and a
  # conversation is resumed in the harness that had it.
  if preset != '' && !restoring
    StartAgent(preset)
  else
    ShowPicker()
  endif
  RedrawTabs()
  CompFocus()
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
  # Only the File Explorer renames.
  for key in ['r', 'R']
    execute 'nnoremap <buffer> <silent> <Space>' .. key .. ' '
          .. (view == 'files' ? '<ScriptCmd>AskRename()<CR>' : '<Nop>')
  endfor
  # Only the File Explorer deletes.  In the Diff Explorer the keys do nothing:
  # without a mapping <Space> would open the file and <Del> would delete a
  # character in it.  <kDel> is the one of the keypad.  The "delete" key of a
  # Mac keyboard is <BS>.
  for key in ['<Del>', '<kDel>'] + (has('mac') ? ['<BS>'] : [])
    execute 'nnoremap <buffer> <silent> <Space>' .. key .. ' '
          .. (view == 'files' ? '<ScriptCmd>AskDelete()<CR>' : '<Nop>')
  endfor
enddef

# Navigation {{{1

# Output of the Built-In Terminal is suspended in Terminal-Normal mode.  The
# Agent keeps drawing.  Before leaving a terminal, go back to Terminal-Job
# mode (what "i" does) so that the shell keeps updating while the cursor is
# somewhere else.
def ResumeTerminal()
  if &buftype == 'terminal' && term_getstatus(bufnr()) =~ 'normal'
    # Not :normal.  That reads the typeahead in a way that blocks the next
    # command-line mapping, so :tt would not toggle the terminal.  "i" here
    # is Terminal-Normal mode's way back to the job.
    feedkeys('i', 'nx')
  endif
enddef

# Arrive in Terminal-Normal mode when the current window has a terminal.
# Agent harness {{{1

# What the Agent tab offers: the label, the command that is started and what is
# said about it.  An empty command is asked for.  The Settings dialog has them too.
export const HARNESSES = [
  {label: 'Claude', cmd: 'claude', note: 'starts `claude`'},
  {label: 'Copilot', cmd: 'copilot', note: 'starts `copilot`'},
  {label: 'Other', cmd: '', note: 'type the command to start'},
]
# What restoring a session needs.
var start_dir = ''
var restoring = false
var recovered: list<dict<any>> = []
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

var comp_ch: channel = null_channel
var comp_agent = 0
var helper_input = false
var shell_input = false
# CTRL-` was typed in the shell, and that ended its Input Mode.
var shell_left_by_key = false
var agent_mode_ok = false
var shell_mode_ok = false
var agent_entering = false
var shell_entering = false
var agent_mode_seq = 0
var shell_mode_seq = 0
var agent_mode_want = 0
var shell_mode_want = 0
# The harness writes, or did a moment ago.  The compositor tells.
var agent_busy = false
# What the compositor was told last, "" when it has to be told again.
var agent_mode_sent = ''
var shell_mode_sent = ''
var layout_sent = ''
# The copy of the screen of a helper, that the editor shows in Standard Mode.
# The compositor sends the rows that changed, "colors" is for
# autoload/avim/shadow.vim.  "changed" has the rows that are not in the buffer
# yet, "pending" is set when there are any that could not be put there.
var shadows: dict<dict<any>> = {
  main: {rows: [], colors: [], changed: {}, pending: false},
  term: {rows: [], colors: [], changed: {}, pending: false},
}

def CompOpen(): bool
  return ch_status(comp_ch) == 'open'
enddef

def CompSend(msg: string)
  if CompOpen()
    ch_sendraw(comp_ch, msg .. "\n")
  endif
enddef

# The compositor owns the window body while this is set.  The editor then
# leaves those cells alone so a redraw cannot paint over a live frame.
def SetHelperOverlay(nr: number, on: bool)
  if nr == 0 || !bufexists(nr) || getbufvar(nr, 'avim_overlay', 0) == (on ? 1 : 0)
    return
  endif
  setbufvar(nr, 'avim_overlay', on ? 1 : 0)
  # The text is the same, and who draws it is not.  Setting an option redraws
  # the whole window.
  for win in win_findbuf(nr)
    setwinvar(win, '&list', false)
  endfor
enddef

# Tell the compositor where the panels are.  This is also done just before
# the screen is drawn, see CompPopups(), so that a panel is never painted at
# its old place.
def CompLayout()
  if !CompOpen() || !has_key(win_ids, 'main')
    return
  endif
  var msg = ''
  # A panel can be in another tab page.
  if win_id2win(win_ids.main) > 0
    var info = getwininfo(win_ids.main)[0]
    var show = comp_agent != 0 && info.bufnr == comp_agent ? 1 : 0
    msg = $'LAYOUT {info.winrow} {info.wincol} {info.height} {info.width} {show}'
  else
    msg = 'LAYOUT 1 1 0 0 0'
  endif
  if has_key(win_ids, 'term') && win_id2win(win_ids.term) > 0
    var tinfo = getwininfo(win_ids.term)[0]
    msg ..= $"\nLAYOUTSHELL {tinfo.winrow} {tinfo.wincol} {tinfo.height} {tinfo.width} 1"
  else
    msg ..= "\nLAYOUTSHELL 1 1 0 0 0"
  endif
  if msg != layout_sent
    layout_sent = msg
    CompSend(msg)
  endif
enddef

# The shell and the Agent paint after the editor frame.  A popup is part of
# that frame, so the compositor must leave those cells alone.
var popup_sent = 'POPUPS 0'

export def CompPopups()
  if !CompOpen()
    return
  endif
  CompLayout()
  var parts: list<string> = []
  for id in popup_list()
    var pos = popup_getpos(id)
    if get(pos, 'visible', 0) == 0 || get(pos, 'width', 0) <= 0
          || get(pos, 'height', 0) <= 0
      continue
    endif
    var opt = popup_getoptions(id)
    var shadow = get(opt, 'shadow', 0) ? 1 : 0
    var width = pos.width + (shadow ? 2 : 0)
    var height = pos.height + (shadow ? 1 : 0)
    add(parts, $'{pos.line} {pos.col} {height} {width}')
    if len(parts) >= 31
      break
    endif
  endfor
  # The completion menu goes over the panels as well.
  var pum = pum_getpos()
  if !empty(pum)
    add(parts, printf('%d %d %d %d', float2nr(pum.row) + 1,
          float2nr(pum.col), float2nr(pum.height), float2nr(pum.width) + 2))
  endif
  var msg = 'POPUPS ' .. len(parts)
  if len(parts) > 0
    msg ..= ' ' .. join(parts, ' ')
  endif
  if msg == popup_sent
    return
  endif
  popup_sent = msg
  CompSend(msg)
enddef

def WaitCompMode(shell: bool): bool
  var started = reltime()

  while !(shell ? shell_mode_ok : agent_mode_ok)
        && reltimefloat(reltime(started)) < 2.0
    sleep 1m
  endwhile
  return shell ? shell_mode_ok : agent_mode_ok
enddef

# What a terminal sends for keys that getcharstr() returns as a special key.
const KEY_BYTES = {
  '<Up>': "\e[A", '<Down>': "\e[B", '<Right>': "\e[C", '<Left>': "\e[D",
  '<Home>': "\e[H", '<End>': "\e[F", '<Insert>': "\e[2~", '<Del>': "\e[3~",
  '<PageUp>': "\e[5~", '<PageDown>': "\e[6~", '<BS>': "\x7f",
  '<S-Tab>': "\e[Z", '<Esc>': "\e", '<CR>': "\r", '<NL>': "\n",
  '<Tab>': "\t", '<Space>': ' ', '<lt>': '<',
  '<F1>': "\eOP", '<F2>': "\eOQ", '<F3>': "\eOR", '<F4>': "\eOS",
  '<F5>': "\e[15~", '<F6>': "\e[17~", '<F7>': "\e[18~", '<F8>': "\e[19~",
  '<F9>': "\e[20~", '<F10>': "\e[21~", '<F11>': "\e[23~", '<F12>': "\e[24~",
  '<PasteStart>': "\e[200~", '<PasteEnd>': "\e[201~",
  # Defined in SetupMappings().
  '<F20>': "\e[99;6u", '<F21>': "\e[99;6u", '<F22>': "\e[99;6u",
  '<F23>': "\e[27;2u", '<F24>': "\e[27;2u",
  '<F25>': "\e[27;5u", '<F26>': "\e[27;5u",
}

# Text for the Agent that goes before those keys, a bracketed paste.
var agent_paste = ''

# Keys that were typed right after the "i" arrived here.  The compositor waits
# for them before it uses the keys that came later, also when there are none.
def DrainTypedKeys(shell: bool)
  var keys = shell ? '' : agent_paste

  while true
    var c = getcharstr(0)
    if c == ''
      break
    endif
    if char2nr(c[0]) == 0x80 || c[0] == "\x80"
      c = get(KEY_BYTES, keytrans(c), '')
    endif
    keys ..= c
  endwhile
  if CompOpen()
    ch_sendraw(comp_ch, (shell ? 'KEYSHELL ' : 'KEYAGENT ')
          .. strlen(keys) .. "\n" .. keys)
  endif
enddef

# Who draws the Agent, and where the keys go: "input" is Input Mode, with
# "overlay" the compositor only paints it, and "standard" makes it send a copy
# for the editor.  The editor takes over when it has that copy.
def SetAgentMode(what: string)
  if agent_mode_sent == what
    return
  endif
  agent_mode_sent = what
  if what != 'standard'
    SetHelperOverlay(comp_agent, true)
  endif
  CompSend('MODE ' .. what)
enddef

def SetShellMode(what: string)
  if shell_mode_sent == what
    return
  endif
  shell_mode_sent = what
  if what != 'standard'
    SetHelperOverlay(term_buf, true)
  endif
  CompSend('MODESHELL ' .. what)
enddef

# Tell the compositor which panel has the cursor.  A helper panel without it is
# painted by the compositor, so that its output does not have to go through
# the editor.
def CompFocus()
  var panel = get(w:, 'avim_panel', '')

  CompSend('FOCUS ' .. (panel == '' ? 'other' : panel))
  if CompOpen() && comp_agent != 0 && bufexists(comp_agent) && !agent_entering
    if panel != 'main' && helper_input
      helper_input = false
      setbufvar(comp_agent, 'avim_helper_input', 0)
    endif
    SetAgentMode(helper_input ? 'input'
          : panel == 'main' ? 'standard' : 'overlay')
  endif
  if HelperShellBuf()
    if panel != 'term'
      shell_left_by_key = false
      shell_entering = false
      if shell_input
        shell_input = false
        setbufvar(term_buf, 'avim_helper_input', 0)
      endif
    endif
    if !shell_entering
      SetShellMode(shell_input ? 'input'
            : panel == 'term' ? 'standard' : 'overlay')
    endif
  endif
  CompLayout()
  SyncCursor(false)
enddef

# "SHADOW row text" and the like: the row and what comes after it.
def ShadowRow(panel: string, what: string, msg: string)
  var at = stridx(msg, ' ')
  var next = stridx(msg, ' ', at + 1)
  var row = str2nr(msg[at + 1 : next - 1])
  var list: list<string> = shadows[panel][what]

  if next < 0 || row >= len(list)
    return
  endif
  list[row] = strpart(msg, next + 1)
  shadows[panel].changed[row] = true
enddef

# A copy starts.  Rows that did not change are not in it.
def ShadowBegin(panel: string, count: number)
  var shadow = shadows[panel]

  for what in ['rows', 'colors']
    var list: list<string> = shadow[what]
    if len(list) > count
      remove(list, count, -1)
    elseif len(list) < count
      extend(list, repeat([''], count - len(list)))
    endif
  endfor
enddef

def OnCompMsg(ch: channel, msg: string)
  if msg =~# '^SHADOW '
    ShadowRow('main', 'rows', msg)
  elseif msg =~# '^SHADOWHL '
    ShadowRow('main', 'colors', msg)
  elseif msg =~# '^BEGINSHADOW '
    ShadowBegin('main', str2nr(msg[12 :]))
  elseif msg == 'ENDSHADOW'
    TakeShadow('main')
  elseif msg =~# '^SHELLTEXT '
    ShadowRow('term', 'rows', msg)
  elseif msg =~# '^SHELLHL '
    ShadowRow('term', 'colors', msg)
  elseif msg =~# '^BEGINSHELL '
    ShadowBegin('term', str2nr(msg[11 :]))
  elseif msg == 'ENDSHELL'
    TakeShadow('term')
  elseif msg =~# '^MODEOK '
    if str2nr(msg[7 :]) == agent_mode_want
      agent_mode_ok = true
    endif
  elseif msg =~# '^SHELLMODEOK '
    if str2nr(msg[12 :]) == shell_mode_want
      shell_mode_ok = true
    endif
  elseif msg == 'LEAVE'
    # The copy comes right after this.
    helper_input = false
    agent_mode_sent = 'standard'
    if comp_agent != 0
      setbufvar(comp_agent, 'avim_helper_input', 0)
    endif
    RedrawStatus()
    SyncCursor()
  elseif msg == 'TERMKEY'
    # LEAVESHELL comes right after this.
    shell_left_by_key = true
  elseif msg == 'LEAVESHELL'
    shell_input = false
    shell_mode_sent = 'standard'
    if term_buf != 0
      setbufvar(term_buf, 'avim_helper_input', 0)
    endif
    RedrawStatus()
    SyncCursor()
  elseif msg =~# '^BUSY '
    agent_busy = msg == 'BUSY 1'
    ReportStatus()
  elseif msg == 'BELL' || msg == 'BELL agent'
    if msg == 'BELL agent'
      avim#session#Attention()
    endif
    if &belloff !~ '\<all\>\|\<term\>'
      echoraw("\x07")
    endif
  elseif msg =~# '^AGENTEXIT '
    if comp_agent != 0
      var nr = comp_agent
      comp_agent = 0
      agent_busy = false
      helper_input = false
      agent_mode_sent = ''
      AgentEnded(nr, str2nr(msg[10 :]))
      CompFocus()
    endif
  elseif msg =~# '^SHELLEXIT '
    if term_buf != 0
      RestartHelperShell(str2nr(msg[10 :]))
    endif
  endif
enddef

def InCmdline(): bool
  return mode()[0] == 'c'
enddef

# Put the copy that arrived in the buffer.  The compositor sends the next one
# after this is done, so that they never pile up here.
def TakeShadow(panel: string)
  if InCmdline()
    # Changing a buffer now would draw over the command line.
    shadows[panel].pending = true
    return
  endif
  try
    FillShadow(panel)
    # The matchparen plugin highlights a position, which has other text now.
    if winbufnr(0) == (panel == 'main' ? comp_agent : term_buf)
          && !empty(get(w:, 'matchparen_ids', []))
      silent! doautocmd <nomodeline> matchparen TextChanged
    endif
  finally
    shadows[panel].pending = false
    if panel == 'main'
      if agent_mode_sent == 'standard'
        SetHelperOverlay(comp_agent, false)
      endif
      CompSend('SHADOWOK')
    else
      if shell_mode_sent == 'standard'
        SetHelperOverlay(term_buf, false)
      endif
      CompSend('SHELLSHADOWOK')
    endif
  endtry
enddef

# Update the rows of the buffer that changed.  There are as many lines as the
# window has, so that it does not end in "~" lines.
def FillShadow(panel: string)
  var nr = panel == 'main' ? comp_agent : term_buf
  var shadow = shadows[panel]
  var rows: list<string> = shadow.rows
  var win = get(win_ids, panel, 0)
  var count = max([1, len(rows), win_id2win(win) > 0 ? winheight(win) : 1])

  if nr == 0 || !bufexists(nr)
    return
  endif
  var changed = sort(mapnew(keys(shadow.changed), (_, v) => str2nr(v)), 'n')
  shadow.changed = {}
  if getbufinfo(nr)[0].linecount != count
    ReplaceLines(nr, rows + repeat([''], count - len(rows)))
    avim#shadow#Paint(nr, shadow.colors)
    return
  endif
  if empty(changed)
    return
  endif
  setbufvar(nr, '&modifiable', true)
  for row in changed
    if row < len(rows)
      setbufline(nr, row + 1, rows[row])
    endif
  endfor
  setbufvar(nr, '&modifiable', false)
  avim#shadow#Paint(nr, shadow.colors, changed)
enddef

def ReplaceLines(nr: number, lines: list<string>)
  var save_shm = &shortmess

  &shortmess ..= 'F'
  setbufvar(nr, '&modifiable', true)
  setbufline(nr, 1, lines)
  if getbufinfo(nr)[0].linecount > len(lines)
    deletebufline(nr, len(lines) + 1, '$')
  endif
  setbufvar(nr, '&modifiable', false)
  &shortmess = save_shm
enddef

# 'emoji' changed.
def AlignPanels()
  for nr in [comp_agent, term_buf]
    if nr != 0 && getbufvar(nr, '&buftype') == 'nofile'
      for win in win_findbuf(nr)
        win_execute(win, 'avim#shadow#Align()')
      endfor
    endif
  endfor
enddef

# Start with an empty copy.
def ClearShadow(panel: string)
  var nr = panel == 'main' ? comp_agent : term_buf
  var win = get(win_ids, panel, 0)

  shadows[panel] = {rows: [], colors: [], changed: {}, pending: false}
  if nr != 0 && bufexists(nr)
    ReplaceLines(nr, repeat([''], win_id2win(win) > 0 ? winheight(win) : 1))
  endif
enddef

def CompConnect()
  var port = getenv('AVIM_COMP_PORT')
  var token = getenv('AVIM_COMP_TOKEN')
  if type(port) != v:t_string || port == '' || type(token) != v:t_string
    return
  endif
  comp_ch = ch_open('127.0.0.1:' .. port, {waittime: 1000})
  if ch_status(comp_ch) != 'open'
    comp_ch = null_channel
    return
  endif
  ch_setoptions(comp_ch, {callback: OnCompMsg, mode: 'nl'})
  CompSend('HELLO editor ' .. token)
enddef

def StartHelperAgent(cmd: string): number
  var info = getwininfo(win_ids.main)[0]
  var nr: number
  starting_agent = true
  var save_shm = &shortmess
  &shortmess ..= 'F'
  try
    enew
    nr = bufnr()
    silent file Agent
    setlocal buftype=nofile bufhidden=hide noswapfile nobuflisted
    setlocal nonumber norelativenumber nowrap nolist nospell
    setlocal signcolumn=no foldcolumn=0
    avim#shadow#Align()
    b:avim_panel = 'main'
    b:avim_helper_input = 0
    b:avim_overlay = 0
    nnoremap <buffer> <silent> i <ScriptCmd>EnterAgentInput()<CR>
    nnoremap <buffer> <silent> a <ScriptCmd>EnterAgentInput()<CR>
  finally
    starting_agent = false
    &shortmess = save_shm
  endtry
  comp_agent = nr
  agent_busy = false
  helper_input = false
  agent_mode_sent = ''
  ClearShadow('main')
  CompLayout()
  CompSend($'START {info.height} {info.width} {cmd}')
  return nr
enddef

def EnterAgentInput()
  if comp_agent == 0
    return
  endif
  # Show Input Mode only after the compositor routes keys to the helper.
  agent_entering = true
  agent_mode_seq += 1
  agent_mode_want = agent_mode_seq
  agent_mode_ok = false
  # Own the hole before the compositor starts painting it.  A redraw while
  # MODEOK is still in flight must not put the shadow back on those cells.
  CompLayout()
  SetAgentMode($'input {agent_mode_want}')
  if !WaitCompMode(false)
    agent_entering = false
    CompFocus()
    return
  endif
  agent_mode_sent = 'input'
  helper_input = true
  agent_entering = false
  setbufvar(comp_agent, 'avim_helper_input', 1)
  DrainTypedKeys(false)
  redrawstatus!
  SyncCursor()
enddef

def HelperShellBuf(): bool
  return CompOpen() && term_buf != 0 && bufexists(term_buf)
        && getbufvar(term_buf, '&buftype') == 'nofile'
        && getbufvar(term_buf, 'avim_panel', '') == 'term'
enddef

def IsShellBuf(nr: number): bool
  if nr <= 0 || !bufexists(nr)
    return false
  endif
  if getbufvar(nr, '&buftype') == 'terminal'
    return getbufvar(nr, 'avim_panel', '') == 'term' || nr == term_buf
  endif
  return CompOpen() && getbufvar(nr, '&buftype') == 'nofile'
        && getbufvar(nr, 'avim_panel', '') == 'term'
enddef

def StartHelperShell(): number
  var nr: number
  var save_shm = &shortmess

  &shortmess ..= 'F'
  try
    enew
    nr = bufnr()
    silent file Built-In\ Terminal
    setlocal buftype=nofile bufhidden=hide noswapfile nobuflisted
    setlocal nonumber norelativenumber nowrap nolist nospell
    setlocal signcolumn=no foldcolumn=0 winfixheight
    avim#shadow#Align()
    b:avim_panel = 'term'
    b:avim_helper_input = 0
    b:avim_overlay = 0
    nnoremap <buffer> <silent> i <ScriptCmd>EnterShellInput()<CR>
    nnoremap <buffer> <silent> a <ScriptCmd>EnterShellInput()<CR>
  finally
    &shortmess = save_shm
  endtry
  term_buf = nr
  term_hidden = false
  term_height = winheight(0)
  term_started = reltime()
  ProtectTerminalBuffer(nr)
  shell_input = false
  shell_mode_sent = ''
  ClearShadow('term')
  LeaveJobMapping()
  CompSend($'STARTSHELL {winheight(0)} {winwidth(0)}')
  # The cursor leaves this window at the end of Layout(), so the shell
  # starts unfocused.
  SetShellMode('overlay')
  CompLayout()
  return nr
enddef

def EnterShellInput()
  if !HelperShellBuf()
    return
  endif
  # Show Input Mode only after the compositor routes keys to the shell.
  shell_entering = true
  shell_mode_seq += 1
  shell_mode_want = shell_mode_seq
  shell_mode_ok = false
  CompLayout()
  SetShellMode($'input {shell_mode_want}')
  if !WaitCompMode(true)
    shell_entering = false
    CompFocus()
    return
  endif
  shell_mode_sent = 'input'
  shell_input = true
  shell_left_by_key = false
  shell_entering = false
  setbufvar(term_buf, 'avim_helper_input', 1)
  DrainTypedKeys(true)
  redrawstatus!
  SyncCursor()
enddef

def RestartHelperShell(status: number)
  if reltimefloat(reltime(term_started)) * 1000 < TERM_MIN_LIFETIME
    echohl WarningMsg
    echomsg 'aVim: the shell of the Built-In Terminal ended right after it started (exit status ' .. status .. ')'
    echohl None
    return
  endif
  var rows = TermIsOpen() ? winheight(win_ids.term) : max([6, &lines / 4])
  var cols = TermIsOpen() ? winwidth(win_ids.term) : &columns
  # The mode stays as it was, also Input Mode.
  CompSend($'STARTSHELL {rows} {cols}')
  term_started = reltime()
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
    if CompOpen()
      nr = StartHelperAgent(cmd)
    else
      nr = term_start(has('win32') ? [&shell, &shellcmdflag, cmd] : [&shell, '-c', cmd],
            {curwin: true})
      if nr != 0
        PlainTerminalWindow()
      endif
    endif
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
  # the default status line with the name and the ruler.  While the terminal
  # is hidden this border is the bottom right corner, so it keeps the mode.
  &l:statusline = MainStatusline()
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
  CompFocus()
  ReportStatus()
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
    # A hidden Built-In Terminal has no window.  It is still this panel when
    # the buffer is the one HideTerminal() hid.
    var on_screen = winbufnr(get(win_ids, panel, -1)) == nr
    var agent = panel == 'main' && get(tabs, 0, -1) == nr
    var hidden_shell = panel == 'term' && term_hidden && nr == term_buf
    if !bufexists(nr) || (!on_screen && !agent && !hidden_shell)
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

# The Built-In Terminal can be hidden.  The buffer and the shell stay.
# term_buf is that buffer, whether or not a window shows it.
var term_buf = 0
var term_hidden = false
var term_height = 0

# The shell of the Built-In Terminal, on every platform: &shell is cmd.exe
# on Windows and the user's shell on Unix.  No "-c".  That would run one
# command and exit, instead of leaving a shell to type in.
def StartShell(hidden: bool): number
  if hidden
    return term_start([&shell], {hidden: true})
  endif
  var nr = term_start([&shell], {curwin: true})
  if nr != 0
    PlainTerminalWindow()
  endif
  return nr
enddef

# A terminal is as wide as its window.  With line numbers, from the user's
# 'number' or a file that was in the window, its lines would not fit in Standard
# Mode.  StartHelperAgent() and StartHelperShell() do this too.
def PlainTerminalWindow()
  setlocal nonumber norelativenumber nolist nospell signcolumn=no foldcolumn=0
enddef

# The buffer cannot be deleted while the terminal is hidden, and :bnext must
# not pull it into the Main Panel.  bufhidden=hide is what lets :hide keep
# the job.
def ProtectTerminalBuffer(nr: number)
  setbufvar(nr, 'avim_panel', 'term')
  setbufvar(nr, '&bufhidden', 'hide')
  setbufvar(nr, '&buflisted', false)
enddef

def DropHiddenTerminal()
  var gone = term_hidden || win_id2win(get(win_ids, 'term', 0)) == 0
  if term_buf != 0 && bufexists(term_buf) && gone
    if HelperShellBuf()
      CompSend('STOPSHELL')
    endif
    silent! remove(getbufvar(term_buf, ''), 'avim_panel')
    execute 'silent! bwipeout! ' .. term_buf
  endif
  term_buf = 0
  term_hidden = false
  term_height = 0
enddef

def TermIsOpen(): bool
  return !term_hidden && win_id2win(get(win_ids, 'term', 0)) > 0
enddef

# Status line of the Main Panel.  It is the bottom right corner while the
# terminal is hidden, and then it carries the mode label.
def MainStatusline(): string
  return term_hidden ? TERM_STATUSLINE : '%='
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
  if HelperShellBuf()
    RestartHelperShell(status)
    return
  endif
  if nr != term_buf && winbufnr(get(win_ids, 'term', -1)) != nr
    return
  endif
  if reltimefloat(reltime(term_started)) * 1000 < TERM_MIN_LIFETIME
    echohl WarningMsg
    echomsg 'aVim: the shell of the Built-In Terminal ended right after it started (exit status ' .. status .. ')'
    echohl None
    return
  endif
  # No window to replace while the terminal is hidden.  Start the new shell
  # in a hidden buffer and show that buffer the next time the panel is opened.
  if !TermIsOpen()
    var new = StartShell(true)
    if new == 0
      return
    endif
    term_started = reltime()
    term_buf = new
    term_hidden = true
    ProtectTerminalBuffer(new)
    WatchJob(new, 'term')
    silent! remove(getbufvar(nr, ''), 'avim_panel')
    execute 'silent! bwipeout! ' .. nr
    return
  endif
  var from = win_getid()
  win_gotoid(win_ids.term)
  var new = StartShell(false)
  if new != 0
    term_started = reltime()
    term_buf = new
    term_hidden = false
    setlocal winfixheight
    ProtectTerminalBuffer(new)
    setwinvar(win_ids.term, '&statusline', TERM_STATUSLINE)
    tnoremap <buffer> <Esc> <C-\><C-N>
    LeaveJobMapping()
    WatchJob(new, 'term')
    silent! remove(getbufvar(nr, ''), 'avim_panel')
    execute 'silent! bwipeout! ' .. nr
  endif
  if from != win_ids.term
    win_gotoid(from)
  endif
enddef

# A running terminal in Terminal-Normal mode shows a snapshot.  Resizing the
# window does not reach the program, and the rows below that snapshot are "~".
# Go back to the job first, so the live screen is what receives the new size.
def ResumePanelTerminal(name: string)
  var win = get(win_ids, name, 0)
  if win_id2win(win) <= 0
    return
  endif
  var buf = winbufnr(win)
  if getbufvar(buf, '&buftype') != 'terminal' || term_getstatus(buf) !~ '^running,normal'
    return
  endif
  var back = win_getid()
  win_gotoid(win)
  ResumeTerminal()
  if win_id2win(back) > 0
    win_gotoid(back)
  endif
enddef

# One picture of the live terminal, so a paint can be told from a quiet screen.
def TerminalPicture(buf: number): string
  var size = term_getsize(buf)
  if len(size) < 2 || size[0] < 1
    return ''
  endif
  var lines: list<string> = [string(size), string(term_getcursor(buf))]
  for row in range(1, size[0])
    add(lines, term_getline(buf, row))
  endfor
  return join(lines, "\n")
enddef

# The program has been told the new size.  Wait until it paints, then until it
# stops writing, so a snapshot taken afterwards is the new screen.  A program
# that does not paint, such as a shell, waits out the first limit and keeps the
# new size.  Never wait past the second limit.
def SettleTerminal(buf: number)
  var waited = 0
  var before = TerminalPicture(buf)
  while waited < 300
    term_wait(buf, 20)
    waited += 20
    if !bufexists(buf) || term_getstatus(buf) !~ '^running'
      return
    endif
    var now = TerminalPicture(buf)
    if now == before
      continue
    endif
    var quiet = 0
    before = now
    while waited < 500 && quiet < 40
      term_wait(buf, 20)
      waited += 20
      if !bufexists(buf) || term_getstatus(buf) !~ '^running'
        return
      endif
      now = TerminalPicture(buf)
      if now == before
        quiet += 20
      else
        before = now
        quiet = 0
      endif
    endwhile
    return
  endwhile
enddef

# The size the program was last told.  [0, 0] when "buf" is not a running
# terminal, so a file in the Main Panel is left alone.
def TermSize(buf: number): list<number>
  if buf <= 0 || getbufvar(buf, '&buftype') != 'terminal'
        || term_getstatus(buf) !~ '^running'
    return [0, 0]
  endif
  var size = term_getsize(buf)
  if len(size) < 2
    return [0, 0]
  endif
  return [0 + size[0], 0 + size[1]]
enddef

# Make the terminal in "name" match its window.  "previous" is its size from
# before the window changed: the resize may already have been reported, so the
# size at this point is not enough to tell.  Redrawing is what reports the
# size (SIGWINCH on Unix, the ConPTY or winpty size on Windows).  When the
# cursor is in that window and the size changed, let the program paint first.
# The next step freezes the screen by entering Terminal-Normal mode.  From any
# other window the program keeps running, so a paint that arrives later is
# still shown.
def FitPanel(name: string, previous: list<number>)
  var win = get(win_ids, name, 0)
  if win_id2win(win) <= 0
    redraw
    return
  endif
  var buf = winbufnr(win)
  var back = win_getid()
  if getbufvar(buf, '&buftype') == 'terminal' && term_getstatus(buf) =~ '^running,normal'
    win_gotoid(win)
    ResumeTerminal()
    if win_id2win(back) > 0
      win_gotoid(back)
    endif
  endif
  redraw
  if back != win || previous == [0, 0]
    return
  endif
  if getbufvar(buf, '&buftype') != 'terminal' || term_getstatus(buf) !~ '^running'
    return
  endif
  var after = TermSize(buf)
  if after == [0, 0] || previous == after
    return
  endif
  SettleTerminal(buf)
  redraw
enddef

# Enter Terminal-Normal mode now, not on a later key.  A queued key skips the
# redraw, and the snapshot would be the screen from before the new size.
def ArriveInTerminalNow()
  if &buftype != 'terminal' || term_getstatus(bufnr()) =~ 'normal'
    return
  endif
  feedkeys("\<C-\>\<C-N>", 'nx')
enddef

def FinishPanelResize(previous: list<number>)
  # The window of the terminal had an empty buffer first, as if it was a file.
  SyncCursor(false)
  FitPanel('main', previous)
  if &buftype == 'terminal'
    ArriveInTerminalNow()
  endif
enddef

# The Agent buffer, when there is one.  Never the Built-In Terminal.
def AgentBuf(): number
  return get(tabs, 0, 0)
enddef

# A bad show used to mark the Agent as the terminal.  Put that mark back.
def RestoreAgentPanel()
  var agent = AgentBuf()
  if agent != 0 && bufexists(agent)
        && getbufvar(agent, '&buftype') == 'terminal'
        && getbufvar(agent, 'avim_panel') != 'main'
    setbufvar(agent, 'avim_panel', 'main')
  endif
enddef

# The shell of the Built-In Terminal, not the Agent.  A bad show used to
# replace term_buf with the Agent and then protect that buffer as the
# terminal, so the next show put a second Agent at the bottom.
def RememberShell(): number
  var main = winbufnr(win_ids.main)
  var agent = AgentBuf()
  if term_buf != 0 && term_buf != main && term_buf != agent
        && bufexists(term_buf)
        && IsShellBuf(term_buf)
    return term_buf
  endif
  for info in getbufinfo()
    if info.bufnr != main && info.bufnr != agent
          && IsShellBuf(info.bufnr)
          && getbufvar(info.bufnr, 'avim_panel') == 'term'
      return info.bufnr
    endif
  endfor
  return 0
enddef

# Close windows that show "buf" besides "keep".  Leave the buffer first.
# Closing a second view of a terminal with the buffer still in the window can
# kill the job, including the Agent, even while the Main Panel shows it.
def CloseDuplicateViews(buf: number, keep: number)
  var back = win_getid()
  for info in getwininfo()
    if info.bufnr != buf || info.winid == keep || info.tabnr != tabpagenr()
      continue
    endif
    if win_id2win(info.winid) <= 0 || len(win_findbuf(buf)) <= 1
      continue
    endif
    win_gotoid(info.winid)
    if bufnr() != buf || len(win_findbuf(buf)) <= 1
      continue
    endif
    var panel = get(w:, 'avim_panel', '')
    unlet! w:avim_panel
    # Another window still shows this buffer, so leaving it does not abandon
    # the job.  A failure leaves the window as it is, and puts the panel
    # mark back.
    try
      enew
    catch
    endtry
    if &buftype == 'terminal' || bufnr() == buf
      if panel != ''
        w:avim_panel = panel
      endif
      continue
    endif
    # Only the empty buffer :enew just created.  A named file stays.
    if bufname() != ''
      continue
    endif
    setlocal bufhidden=wipe noswapfile nobuflisted
    try
      close!
    catch
    endtry
  endfor
  if win_id2win(back) > 0
    win_gotoid(back)
  endif
enddef

# Drop the window just opened for the terminal.  Same rule as above: never
# close it while it still shows a buffer that must keep running.
def DiscardNewWindow(split: number, here: number)
  if win_id2win(split) > 0
    if win_getid() != split
      win_gotoid(split)
    endif
    if len(win_findbuf(bufnr())) > 1
      var panel = get(w:, 'avim_panel', '')
      var was = bufnr()
      unlet! w:avim_panel
      try
        enew
      catch
      endtry
      if bufnr() == was && panel != ''
        w:avim_panel = panel
      endif
    endif
    if &buftype != 'terminal' && bufnr() != winbufnr(win_ids.main)
          && get(b:, 'avim_panel', '') == '' && bufname() == ''
      setlocal bufhidden=wipe noswapfile nobuflisted
      try
        close!
      catch
      endtry
    endif
  endif
  if win_id2win(here) > 0
    win_gotoid(here)
  endif
enddef

# Hide the Built-In Terminal.  Does nothing when it is already hidden.  :hide
# keeps the job, on every platform.  The window variable is what makes Vim
# refuse to close a panel, so it is cleared for this one command and the
# buffer variable keeps the shell protected.
export def HideTerminal()
  if !TermIsOpen()
    return
  endif
  var from = win_getid()
  var in_term = from == win_ids.term
  # Taken before the window grows.  FitPanel compares against this, because
  # the new size may already have been reported by the time it runs.
  var previous = TermSize(winbufnr(win_ids.main))
  # The Agent may be showing a snapshot of the old height.  Resume it before
  # the window grows, or that snapshot is what gets taller.
  ResumePanelTerminal('main')
  try
    if win_getid() != win_ids.term && win_gotoid(win_ids.term) == 0
      return
    endif
    # This window is a second Agent, not the shell.  Close that view and
    # keep the real shell.  Do not record the Agent as the terminal.
    var shown = bufnr()
    var agent = AgentBuf()
    if &buftype == 'terminal'
          && (shown == winbufnr(win_ids.main) || (agent != 0 && shown == agent))
      var dup = win_getid()
      CloseDuplicateViews(shown, win_ids.main)
      RestoreAgentPanel()
      term_buf = RememberShell()
      if term_buf != 0
        ProtectTerminalBuffer(term_buf)
      endif
      if win_id2win(dup) > 0 && winbufnr(dup) == shown
        if !in_term
          win_gotoid(from)
        endif
        return
      endif
      term_hidden = true
      win_ids.term = 0
      setwinvar(win_ids.main, '&statusline', TERM_STATUSLINE)
      if in_term || !win_gotoid(from)
        win_gotoid(win_ids.main)
      endif
      return
    endif
    # A file in this window is not the shell.  Hiding it would record that
    # file as the terminal and refuse to delete it afterwards.
    if &buftype != 'terminal' && !IsShellBuf(bufnr())
      if !in_term && win_id2win(from) > 0
        win_gotoid(from)
      endif
      return
    endif
    # Terminal-Normal mode suspends output.  Go back to the job first, so the
    # shell keeps updating while nobody is looking at it.
    ResumeTerminal()
    term_height = winheight(0)
    term_buf = bufnr()
    ProtectTerminalBuffer(term_buf)
    var wid = win_getid()
    unlet! w:avim_panel
    try
      # :hide, not :quit.  A running terminal is a changed buffer, and :hide is
      # what keeps the job on Unix and on Windows.
      execute 'hide'
    catch
      setwinvar(wid, 'avim_panel', 'term')
      if !in_term
        win_gotoid(from)
      endif
      return
    endtry
    if win_id2win(wid) > 0
      setwinvar(wid, 'avim_panel', 'term')
      if !in_term
        win_gotoid(from)
      endif
      return
    endif
    term_hidden = true
    win_ids.term = 0
    setwinvar(win_ids.main, '&statusline', TERM_STATUSLINE)
    if in_term || !win_gotoid(from)
      win_gotoid(win_ids.main)
    endif
  finally
    # Report the new height while the Agent is still a live terminal, then
    # enter Terminal-Normal mode if the cursor is in it.  Otherwise the next
    # key would go to the Agent.
    FinishPanelResize(previous)
    CompLayout()
  endtry
enddef

# How tall the terminal may be without swallowing the Main Panel.  The saved
# height is from the last time it was shown, which may be taller than the
# screen is now.  A short console on Windows hits this the same way a resized
# macOS or Linux terminal does.
def ClampTermHeight(): number
  var want = term_height > 0 ? term_height : max([6, &lines / 4])
  var room = winheight(0)
  # laststatus 2 gives the new window a status line.  That row comes out of
  # the Main Panel's text height, so it has to be reserved here.
  var status = &laststatus == 0 ? 0 : 1
  var keep = max([&winminheight, 3]) + status
  if room <= keep
    keep = max([&winminheight, 1]) + status
  endif
  if room <= keep
    return 1
  endif
  return min([want, room - keep])
enddef

# Show the Built-In Terminal under the Main Panel.  The cursor stays in the
# window that has it, unless "enter" is true, for going to the terminal.  Does
# nothing when it is already shown.
export def ShowTerminal(enter: bool = false)
  if TermIsOpen()
    return
  endif
  RestoreAgentPanel()
  term_buf = RememberShell()
  if term_buf == 0 || !bufexists(term_buf) || !IsShellBuf(term_buf)
    return
  endif
  var shell = term_buf
  var main_buf = winbufnr(win_ids.main)
  var previous = TermSize(main_buf)
  var from = win_getid()
  if win_gotoid(win_ids.main) == 0
    return
  endif
  # Terminal-Normal mode suspends output.  Resume before leaving, or the
  # Agent stays frozen at the old size when the window shrinks.
  ResumeTerminal()
  # A second view of the Agent is not the terminal.  A file open in the Main
  # Panel may also be open in a split the user made: that split stays.
  if getbufvar(main_buf, '&buftype') == 'terminal'
    CloseDuplicateViews(main_buf, win_ids.main)
  endif
  var agent = AgentBuf()
  if agent != 0 && agent != main_buf
        && getbufvar(agent, '&buftype') == 'terminal'
    CloseDuplicateViews(agent, win_ids.main)
  endif
  if win_gotoid(win_ids.main) == 0
    FinishPanelResize(previous)
    return
  endif
  var height = ClampTermHeight()
  var here = win_getid()
  try
    # :new, never :split.  :split shows the Main Panel buffer in the new
    # window.  Leaving that buffer with 'bufhidden' wipe makes close_buffer()
    # kill the job even while the Main Panel still shows it.  :new starts an
    # empty buffer.  These are the same Ex commands on Linux, macOS and
    # Windows.  Vim9 reads "6new" as a range and wants a colon in front of
    # it.  A height on :new does not equalize the other windows, so the Main
    # Panel is resized once, to the height it will keep.
    try
      execute 'keepalt belowright :' .. height .. 'new'
    catch
      if win_getid() != here
        DiscardNewWindow(win_getid(), here)
      endif
      return
    endtry
    if win_getid() == here
      return
    endif
    var split = win_getid()
    if winheight(0) != height
      try
        execute 'resize' height
      catch
      endtry
    endif
    # The shell is already in this window.  Keep it.
    if !(bufnr() == shell && IsShellBuf(shell))
      # Anything else that is already a terminal, the Main Panel's buffer, or
      # a panel buffer is not the scratch.  Do not wipe it, and do not call
      # it the shell.
      if &buftype == 'terminal' || IsShellBuf(bufnr())
            || bufnr() == main_buf || bufnr() == shell
            || get(b:, 'avim_panel', '') != ''
        DiscardNewWindow(split, here)
        return
      endif
      # 'hide', not 'wipe'.  Wiping this scratch while :buffer runs can leave
      # the window on its alternate buffer, which is the Agent.  The success
      # check used to accept any terminal, so that window became a second
      # Agent and the next show repeated it.
      setlocal nobuflisted noswapfile bufhidden=hide nowinfixbuf
      var scratch = bufnr()
      # 'switchbuf' can jump to another window or open a tab instead of
      # showing the shell here.  Put it back even when the command fails.
      var save_swb = &switchbuf
      &switchbuf = ''
      try
        # :buffer prints the file info on the command line.  This is not that.
        execute 'silent keepalt buffer ' .. shell
        # The shell must not take the Main Panel, on any 'switchbuf' value.
        if winbufnr(win_ids.main) == shell && main_buf != shell
              && bufexists(main_buf)
          win_execute(win_ids.main, 'silent keepalt buffer ' .. main_buf)
        endif
      catch
      finally
        &switchbuf = save_swb
      endtry
      if scratch != bufnr() && scratch != main_buf && scratch != shell
            && bufexists(scratch) && bufname(scratch) == ''
            && getbufvar(scratch, '&buftype') != 'terminal'
            && getbufvar(scratch, 'avim_panel', '') == ''
        execute 'silent! bwipeout! ' .. scratch
      endif
      if win_getid() != split || bufnr() != shell
        DiscardNewWindow(split, here)
        return
      endif
    endif
    # The Main Panel keeps its buffer.  Two windows on the shell would make
    # Vim size the job to the shorter one, on Unix and on Windows.
    if winbufnr(win_ids.main) == shell && main_buf != shell
      DiscardNewWindow(split, here)
      return
    endif
    setwinvar(win_ids.main, '&statusline', '%=')
    setlocal winfixheight
    &l:statusline = TERM_STATUSLINE
    w:avim_panel = 'term'
    win_ids.term = win_getid()
    term_buf = shell
    term_hidden = false
    ProtectTerminalBuffer(shell)
    RestoreAgentPanel()
    if !HelperShellBuf()
      PlainTerminalWindow()
      tnoremap <buffer> <Esc> <C-\><C-N>
      LeaveJobMapping()
    endif
  finally
    # Before the size is settled: a terminal in the Main Panel is put back in
    # Terminal-Normal mode there, when the cursor is in it.
    if !enter && win_id2win(from) > 0
      win_gotoid(from)
    endif
    FinishPanelResize(previous)
    CompLayout()
  endtry
enddef

# Hide the Built-In Terminal when it is on the screen, and show it when it
# is hidden.
export def ToggleTerminal()
  # ":toggleterminal" is a command of Vim, also without the panels.
  if !has_key(win_ids, 'term') || !has_key(win_ids, 'main')
    echohl ErrorMsg
    echomsg 'aVim: there are no panels'
    echohl None
    return
  endif
  if TermIsOpen()
    HideTerminal()
  else
    ShowTerminal()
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
  ReportStatus()
enddef

# Shift+Escape and Ctrl+Escape leave Terminal-Job mode in the current terminal
# buffer.  Only terminals that tell Vim about the modifier can do this, the
# others send a plain <Esc>.  CTRL-] does the same everywhere, no agent harness
# uses it.  The sequences of such terminals are keys that are not used for
# anything else.
def LeaveJobMapping()
  if CompOpen()
    # In Input Mode the compositor has the keys.  It knows the ones below
    # that are not from the user.
    var KeyNames = (keys: list<string>) =>
      join(map(keys, (_, k) => k =~ '^<.*>$' ? k : keytrans(k)), ' ')
    CompSend('LEAVEKEYS ' .. KeyNames(UserKeys('avim_leave_key')))
    CompSend('EDITORKEYS ' .. KeyNames(['<C-S-c>', '<C-`>'] + UserKeys('avim_commit_key')))
    return
  endif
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
  if name == 'term' && !TermIsOpen()
    ShowTerminal(true)
    return
  endif
  ResumeTerminal()
  win_gotoid(win_ids[name])
  ArriveInTerminal()
  CompFocus()
enddef

# Whether CTRL-` was typed in the shell that the compositor runs.  The key left
# Input Mode, and it can get here before the message about that does.
def TypedInHelperShell(): bool
  var started = reltime()

  while shell_input && reltimefloat(reltime(started)) < 0.5
    sleep 1m
  endwhile
  var typed = shell_left_by_key || shell_input
  shell_left_by_key = false
  return typed
enddef

# CTRL-`: type in the Built-In Terminal, from anywhere.  Shows it when it is
# hidden.  When the user is typing there already it is hidden, and the cursor
# goes to the Agent, in Standard Mode.  "job" is true when the key was typed in
# Terminal-Job mode.
def TypeInTerminal(job: bool = false)
  if TermIsOpen() && win_getid() == win_ids.term && (job || TypedInHelperShell())
    ShowBuffer(AgentBuf())
    HideTerminal()
    if win_getid() != win_ids.main
      Goto('main')
    endif
    return
  endif
  # The window that is left may have a terminal that is not a panel.
  ResumeTerminal()
  if TermIsOpen()
    win_gotoid(win_ids.term)
  else
    ShowTerminal(true)
  endif
  # There may be no room for it.
  if !TermIsOpen() || win_getid() != win_ids.term
    return
  endif
  CompFocus()
  if HelperShellBuf()
    EnterShellInput()
  else
    ResumeTerminal()
  endif
enddef

# The Session Explorer, with the cursor on this session.  False without panels.
export def OpenSessions(): bool
  if !has_key(left_bufs, 'sessions') || win_id2win(win_ids.diff) == 0
    return false
  endif
  GotoView('sessions')
  RedrawView('sessions')
  for r in avim#session#Rows()
    var lnum = r.on ? FindKey('sessions', 'session:' .. r.id) : 0
    if lnum > 0
      cursor(lnum, 1)
      MarkCursorLine()
    endif
  endfor
  return true
enddef

# This session was chosen in the Session Explorer of another one: show the
# Agent, so that it is seen where it is, and keep the cursor in the list, for
# the next choice.  The open files stay open.
export def ShowSessions()
  # A dialog that waits for an answer keeps the keys and the screen.
  if empty(tabs) || !empty(filter(popup_list(),
        (_, id) => !empty(popup_getoptions(id)->get('filter', ''))))
    return
  endif
  if mode() == 't'
    feedkeys("\<C-\>\<C-N>", 'nx')
  elseif mode() =~# '^[iR]'
    stopinsert
  endif
  ShowBuffer(tabs[0])
  OpenSessions()
enddef

# Tell the helper of the Agent where the server for another device is, '' when
# there is none.
export def Remote(where: string)
  CompSend('REMOTE ' .. (where == '' ? '0' : where .. ' ' .. avim#session#Id()))
enddef

# The dialog of the server is about to open.  The keys go to the editor, and not
# to an agent or a shell.  Returns the panel to go back to.
export def RemoteBegin(): string
  if empty(tabs) || win_id2win(get(win_ids, 'diff', 0)) == 0
    return ''
  endif
  if mode() == 't'
    feedkeys("\<C-\>\<C-N>", 'nx')
  elseif mode() =~# '^[iR]'
    stopinsert
  endif
  var panel = get(w:, 'avim_panel', '')
  Goto('diff')
  return panel
enddef

# This computer has the sessions again: show what was done meanwhile.
export def RemoteEnd(panel: string)
  if panel != '' && win_id2win(get(win_ids, panel, 0)) > 0
    Goto(panel)
  endif
  silent! checktime
  Refresh()
  RedrawView('files')
  RedrawSessions()
  RedrawTabs()
enddef

# Start the agent that was chosen on the other device.
export def RemoteAgent(cmd: string)
  if AgentRunning() || empty(tabs)
    return
  endif
  var program = matchstr(cmd, '^\s*\zs[^ \t;|&<>()]\+')
  if !executable(program)
    avim#session#SendLine('REMOTEERR ' .. program .. ' was not found in $PATH.')
    return
  endif
  StartAgent(cmd)
enddef

export def RedrawSessions()
  RedrawView('sessions')
enddef

var name_shown = false

# A name that does not fit the panel, with its counts, is shown in full in the
# command line.
def ShowSessionName()
  if get(b:, 'avim_view', '') != 'sessions'
    return
  endif
  var item = CursorItem()
  var text = empty(item) || !item.cut ? ''
        : strcharpart(item.name .. item.counts, 0, &columns - 12)
  # Leave a message of something else alone.
  if text != '' || name_shown
    echo text
  endif
  name_shown = text != ''
enddef

# Show "view" in the left panel and go there.
export def GotoView(view: string)
  ShowView(view)
  Goto('diff')
enddef

# Show "view" (one of VIEWS) in the left panel, without moving the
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
  # A hidden terminal is not a place <Tab> can land.
  var names: list<string> = []
  for name in PANELS
    if name != 'term' || TermIsOpen()
      add(names, name)
    endif
  endfor
  var cur = -1
  var curid = win_getid()
  for i in range(len(names))
    if get(win_ids, names[i], -1) == curid
      cur = i
      break
    endif
  endfor
  if cur == -1 || len(names) == 0
    # not in a panel (e.g. a help window): go to the Main Panel
    Goto('main')
    return
  endif
  var n = len(names)
  Goto(names[((cur + step) % n + n) % n])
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

# CTRL-] in Normal mode.  It is the key that leaves a job, and in a panel that
# is already in Standard Mode Vim would take it for a tag jump.  Without tags
# that ends in a "hit-enter" prompt, which takes the <Space> of the next key.
# So it does nothing there, unless there are tags to jump to.
def TagKey(): string
  if get(b:, 'avim_panel', '') != '' && empty(tagfiles()) && &tagfunc == ''
        && !(exists('+cscopetag') && eval('&cscopetag'))
    return ''
  endif
  return "\<C-]>"
enddef

def SetupMappings()
  # A mapping of the user's own stays.
  if maparg('<C-]>', 'n') == ''
    nnoremap <silent> <expr> <C-]> TagKey()
    # A terminal can report that it sends keys in full and still send this one
    # as the plain character, Vim's own terminal does.  Vim then skips the
    # mapping above for it, so map the character as well.
    execute "nnoremap <silent> <expr> \x1d TagKey()"
  endif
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
  # The Built-In Terminal.  A mapping of the user's own stays.  The CTRL-\ CTRL-N
  # goes to Normal mode from every mode.
  for mode in ['n', 'x', 's', 'i', 't']
    if maparg('<C-`>', mode) == ''
      execute mode .. 'noremap <silent> <C-`> <C-\><C-N><ScriptCmd>TypeInTerminal('
            .. (mode == 't' ? 'true' : '') .. ')<CR>'
    endif
  endfor
  # Many terminals send the same for it as for CTRL-Space and CTRL-@.  Use that
  # only where Vim does not, and a job gets it as before.
  if empty(filter(UserKeys('avim_leave_key') + UserKeys('avim_commit_key'),
        (_, k) => k =~? '^<\%(C-Space\|C-@\|Nul\)>$'))
    for mode in ['n', 'x']
      if maparg('<C-@>', mode) == ''
        execute mode .. 'noremap <silent> <C-@> <C-\><C-N><ScriptCmd>TypeInTerminal()<CR>'
      endif
    endfor
  endif
  nnoremap <silent> <Space>c <ScriptCmd>avim#commit#Open()<CR>
  nnoremap <silent> <Space>l <ScriptCmd>avim#search#Open()<CR>
  nnoremap <silent> <Space>o <ScriptCmd>avim#fsearch#Open()<CR>
  nnoremap <silent> <Space>w <ScriptCmd>avim#session#Open()<CR>
  nnoremap <silent> <Space>a <ScriptCmd>avim#session#NextLook()<CR>
  nnoremap <silent> [w <ScriptCmd>avim#session#Cycle(-1)<CR>
  nnoremap <silent> ]w <ScriptCmd>avim#session#Cycle(1)<CR>
  nnoremap <silent> <Tab> <ScriptCmd>Cycle()<CR>
  nnoremap <silent> <S-Tab> <ScriptCmd>NextTab()<CR>
  nnoremap <silent> <Space>d <ScriptCmd>GotoView('diff')<CR>
  nnoremap <silent> <Space>f <ScriptCmd>GotoView('files')<CR>
  nnoremap <silent> <Space>m <ScriptCmd>Goto('main')<CR>
  nnoremap <silent> <Space>n <ScriptCmd>NewFile()<CR>
  nnoremap <silent> <Space>s <ScriptCmd>SaveCurrent()<CR>
  nnoremap <silent> <Space>t <ScriptCmd>ToggleTerminal()<CR>
  # Also mapped where it does nothing: <Space> opens a file in an explorer, and
  # then the "x" would delete a character in it.
  nnoremap <silent> <Space>x <ScriptCmd>CloseCurrentTab()<CR>
  nnoremap <silent> <Space>q <ScriptCmd>Quit()<CR>
  # The same, for the "p".  A mapping of the user's own stays.
  if maparg('<Space>p', 'n') == ''
    nnoremap <silent> <Space>p <ScriptCmd>avim#preview#Open()<CR>
  endif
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
    autocmd CursorMoved * if get(w:, 'avim_panel', '') == 'diff' | MarkCursorLine(true) | ShowSessionName() | endif
    autocmd BufWinEnter * OnBufWinEnter()
    autocmd OptionSet number ForceNumber()
    autocmd ModeChanged * OnModeChanged()
    autocmd WinEnter * CompFocus()
    autocmd OptionSet emoji AlignPanels()
    autocmd CmdlineEnter * SyncCursor()
    autocmd SafeState * if CursorWanted() != cursor_wanted | SyncCursor(false) | endif
    autocmd CmdlineLeave * FlushHelperShadows()
    autocmd VimLeave * RestoreCursor()
    autocmd TextChanged,InsertLeave,BufWritePost * OnTextChanged()
    autocmd FileChangedShellPost * avim#comment#Show(str2nr(expand('<abuf>')))
  augroup END
enddef

# Restoring a session {{{1

# What this session needs to come back: the files that are open.  Paths below the directory of the session are
# relative, so that they survive a move.  {} without panels.
export def Snapshot(): dict<any>
  if empty(tabs) || !has_key(win_ids, 'main') || win_id2win(win_ids.main) == 0
    return {}
  endif
  var shown = winbufnr(win_ids.main)
  var files: list<dict<any>> = []
  for nr in LiveTabs()[1 :]
    if getbufvar(nr, '&buftype') != '' || bufname(nr) == ''
      continue
    endif
    var path = fnamemodify(bufname(nr), ':p')
    if stridx(path, start_dir .. '/') == 0 || stridx(path, start_dir .. '\') == 0
      path = strpart(path, strlen(start_dir) + 1)
    endif
    # A restored file that was not shown yet is still where it was saved.
    # Of another hidden one the column is in the mark that was set on leaving
    # it.
    var lnum = getbufinfo(nr)[0].lnum
    var left = getmarklist(nr)->filter((_, m) => m.mark == "'\"" && m.pos[1] == lnum)
    var at = getbufvar(nr, 'avim_at', [lnum, empty(left) ? 1 : left[0].pos[2]])
    if nr == shown
      var pos = getcurpos(win_ids.main)
      at = [pos[1], pos[2]]
    endif
    add(files, {path: path, line: at[0], col: at[1]})
  endfor
  return {tabs: files, dir: start_dir}
enddef

# Entering a buffer moves to the start of the line with 'startofline', so the
# cursor of a restored file is put back when the file is first shown.
def OnRestoredShown()
  if exists('b:avim_at')
    cursor(b:avim_at[0], b:avim_at[1])
    unlet b:avim_at
  endif
enddef

# A swap file with changes is from an editor that was killed: take them back.
# Nothing is written, and the swap file stays until the buffer is.
def OnSwapExists()
  var info = swapinfo(v:swapname)
  if !get(info, 'dirty', 0)
    v:swapchoice = 'e'
    return
  endif
  v:swapchoice = 'r'
  recovered->add({file: expand('<afile>:p'), swap: v:swapname, pid: get(info, 'pid', 0)})
enddef

# The recovered text was written: the old swap file is not needed, unless the
# editor that made it still runs.
def OnRecoveredWritten(swap: string, pid: number)
  if has('unix') && pid > 0
    system('kill -0 ' .. pid)
    if v:shell_error == 0
      return
    endif
  endif
  delete(swap)
enddef

def RestoreTabs(saved: dict<any>)
  recovered = []
  augroup avim_restore
    autocmd!
    autocmd SwapExists * OnSwapExists()
  augroup END
  for t in get(saved, 'tabs', [])
    try
      var path = isabsolutepath(t.path) ? t.path : start_dir .. '/' .. t.path
      # A file that is gone is skipped.
      if filereadable(path)
        win_execute(win_ids.main, 'silent! hide edit ' .. fnameescape(path))
        var nr = bufnr(fnameescape(path))
        if nr > 0
          var at: list<number> = [t.line, t.col]
          setbufvar(nr, 'avim_at', at)
          execute $'autocmd! BufWinEnter <buffer={nr}> ++once OnRestoredShown()'
        endif
      endif
    catch
      # A damaged entry, the others are still opened.
    endtry
  endfor
  autocmd! avim_restore
  # The files are tabs again, the Agent is what is shown.
  if !empty(tabs)
    ShowBuffer(tabs[0])
  endif
  for r in recovered
    var nr = bufnr(fnameescape(r.file))
    if nr > 0
      execute $'autocmd BufWritePost <buffer={nr}> ++once OnRecoveredWritten('
            .. $'{string(r.swap)}, {r.pid})'
    endif
  endfor
  if !empty(recovered)
    echomsg 'aVim: recovered unsaved changes in '
          .. join(mapnew(recovered, (_, r) => fnamemodify(r.file, ':t')), ', ')
          .. ', :write keeps them'
  endif
  RedrawTabs()
enddef

# Session 1, when the sessions that were left on disk are restored: open its
# files.
export def RestoreSession(saved: dict<any>)
  if empty(saved) || get(saved, 'dir', '') !=# start_dir || empty(tabs)
    return
  endif
  RestoreTabs(saved)
enddef

export def AgentRunning(): bool
  return !empty(tabs) && tabs[0] != picker_buf && bufexists(tabs[0])
enddef

# What the Session Explorer of every session shows for this one: what the agent
# does, and the changes that are in the Diff Explorer.
export def ReportStatus()
  var added = 0
  var deleted = 0
  for e in get(last_data, 'tracked', [])
    # "-" for a binary file
    if !empty(e.counts)
      added += str2nr(e.counts[0])
      deleted += str2nr(e.counts[1])
    endif
  endfor
  avim#session#Report(!AgentRunning() ? 0 : agent_busy ? 2 : 1, added, deleted,
        len(get(last_data, 'untracked', [])))
enddef

# Main Panel tabs {{{1

# The names of the tabs of the Main Panel.
export def TabLabels(): list<string>
  var labels: list<string> = []
  for nr in LiveTabs()
    var label = nr == tabs[0] ? 'Agent' : ShortName(nr)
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
  CompLayout()
enddef

# Go to the next (or previous, with a negative "step") tab of the Main Panel.
export def NextTab(step: number = 1)
  var live = LiveTabs()
  var n = len(live)
  var idx = max([0, index(live, winbufnr(win_ids.main))])
  ShowBuffer(live[((idx + step) % n + n) % n])
enddef

# What the name of buffer "nr" is in a tab, a dialog and a message.
def ShortName(nr: number): string
  var name = fnamemodify(bufname(nr), ':t')
  if name != ''
    return name
  endif
  return IsUntitled(nr) ? 'Untitled' : '[No Name]'
enddef

# A file made with <Space>n that does not have a name yet.
def IsUntitled(nr: number): bool
  return bufname(nr) == '' && getbufvar(nr, 'avim_untitled', false)
enddef

# There is no text in it, so there is nothing to save.
def IsEmptyUntitled(nr: number): bool
  return IsUntitled(nr) && getbufline(nr, 1, '$') == ['']
enddef

# <Space>n: a new empty file, in a tab of its own.  The cursor goes there, in
# Standard Mode.
def NewFile()
  # Not ":enew", that uses an empty buffer again instead of making a new one.
  var nr = bufadd('')
  bufload(nr)
  setbufvar(nr, '&buflisted', true)
  setbufvar(nr, 'avim_untitled', true)
  ShowBuffer(nr)
  Goto('main')
enddef

# Ask for the name to write the new file "nr" under.  "then" is what to do once
# it is written, "close", "quit" or "stay".  "path", "error" and "replace" are what was
# typed before, why that was not written and the file that <CR> may replace.
def AskName(nr: number, then: string, path: string = '', error: string = '',
    replace: string = ''): bool
  ShowBuffer(nr)
  var back = then == 'close' ? $"avim#CloseTab('', {nr})"
        : then == 'quit' ? 'avim#Quit()' : ''
  if avim#close#OpenName('Save ' .. ShortName(nr), $"avim#SaveNew({nr}, '{then}')",
        back, path, error, replace)
    return true
  endif
  echohl ErrorMsg
  echomsg 'aVim: the window is too small to ask for a file name, use :write {name}'
  echohl None
  return false
enddef

# The answer of the dialog of AskName().
export def SaveNew(nr: number, then: string)
  if winbufnr(win_ids.main) != nr || !IsUntitled(nr)
    return
  endif
  var path = avim#close#Path()
  # A relative path starts in the current directory of aVim, also when the
  # window has one of its own.
  var full = path =~ '^\~' ? fnamemodify(path, ':p')
        : isabsolutepath(path) ? path : getcwd(-1) .. '/' .. path
  var exists = !isdirectory(full) && getftype(full) != ''
  var replace = avim#close#Replace()
  if exists && !replace
    if filewritable(full) == 1
      AskName(nr, then, path, 'File exists. Save again to replace it.', path)
    else
      AskName(nr, then, path, 'File exists and cannot be written.')
    endif
    return
  endif

  var filetype = getbufvar(nr, '&filetype')
  var error = ''
  try
    win_execute(win_ids.main,
          (exists ? 'write! ' : 'write ') .. fnameescape(full), '')
  catch
    error = substitute(v:exception, '^Vim(\a\+):', '', '')
    # The name is in the line above, without it the reason fits.
    error = substitute(error, '\V (' .. escape(full, '\') .. ')', '', '')
  endtry
  if error != ''
    # ":write" gives the buffer the name before it writes.  Take it back, the
    # file is still a new one.
    if bufname(nr) != ''
      win_execute(win_ids.main, 'silent! keepalt :0file')
      setbufvar(nr, '&filetype', filetype)
      setbufvar(nr, '&modified', true)
      RedrawTabs()
    endif
    AskName(nr, then, path, error)
    return
  endif
  # ":write" asked a question and it was refused, or 'cpoptions' has no "F".
  if bufname(nr) == ''
    return
  endif
  LoadHead(nr)
  RedrawTabs()
  Refresh()
  RedrawView('files')
  if then == 'close'
    CloseTab()
  elseif then == 'quit'
    Quit('save')
  endif
enddef

# <Space>s: write the file with the cursor and keep it open.  A new file is asked
# for its name first.
def SaveCurrent()
  var error = ''
  if &buftype =~ '^[ntp]'
    # An explorer or a terminal.  Say so, or it looks like a file was written.
    error = 'aVim: there is no file here to save'
  elseif IsUntitled(bufnr())
    AskName(bufnr(), 'stay')
    return
  else
    try
      write
    catch
      error = substitute(v:exception, '^Vim(\a\+):', '', '')
    endtry
  endif
  if error != ''
    echohl ErrorMsg
    echomsg error
    echohl None
  endif
enddef

# Close the tab that is shown in the Main Panel: the file is no longer open.
# The Agent cannot be closed.  For a file with changes that are not written a
# dialog asks what to do, so that they cannot get lost by accident.  It calls
# this again with "how" set to "save" or "discard" and the buffer it asked
# about.  The panels stay.
export def CloseTab(how: string = '', asked: number = 0)
  var nr = winbufnr(win_ids.main)
  var live = LiveTabs()
  var idx = index(live, nr)
  if idx < 1 || (how != '' && nr != asked)
    return
  endif
  if IsUntitled(nr)
    # Without text there is nothing to lose, also when 'modified' is set.
    if how == 'discard' || IsEmptyUntitled(nr)
      ShowBuffer(live[idx - 1])
      filter(tabs, (_, n) => n != nr)
      execute 'bwipeout! ' .. nr
      RedrawTabs()
      return
    endif
    if how == 'save'
      AskName(nr, 'close')
    elseif !avim#close#Open('Close file', [ShortName(nr)], $"avim#CloseTab('%s', {nr})")
      echohl ErrorMsg
      echomsg 'aVim: Untitled has changes that are not written, write it first or use :bdelete!'
      echohl None
    endif
    return
  endif
  if how == 'save'
    try
      win_execute(win_ids.main, 'write', '')
    catch
      echohl ErrorMsg
      echomsg substitute(v:exception, '^Vim(\a\+):', '', '')
      echohl None
      return
    endtry
    # ":write" asked whether to overwrite a newer file, and that was refused.
    if getbufvar(nr, '&modified')
      return
    endif
  elseif how == '' && getbufvar(nr, '&modified')
    if avim#close#Open('Close file', [ShortName(nr)], $"avim#CloseTab('%s', {nr})")
      return
    endif
    echohl ErrorMsg
    echomsg 'aVim: ' .. fnamemodify(bufname(nr), ':t')
          .. ' has changes that are not written, write it first or use :bdelete!'
    echohl None
    return
  endif
  # Show the tab on the left of it, then the file can go.
  ShowBuffer(live[idx - 1])
  filter(tabs, (_, n) => n != nr)
  execute (how == 'discard' ? 'bdelete! ' : 'bdelete ') .. nr
  RedrawTabs()
enddef

# The buffers with changes that ":qall" would complain about, also when they are
# not shown.
def UnsavedBuffers(): list<number>
  return getbufinfo({bufmodified: 1})->mapnew((_, b) => b.bufnr)
        ->filter((_, nr) => getbufvar(nr, '&buftype') !~ '^[ntp]'
          && !IsEmptyUntitled(nr))
enddef

# <Space>q: do ":qall!".  A dialog asks first, and calls this again with "how"
# set to "save" or "discard" when there are changes that are not written, and to
# "yes" when there are none.
export def Quit(how: string = '')
  var error = ''
  var many = avim#session#Many()
  if many && how != 'save'
    # The other sessions are asked about their files too.
    avim#quit#Request()
    return
  endif
  if how == 'save'
    # The new files need a name first, one at a time.  The others are written
    # after that, so that <Esc> in the question for a name leaves them as they
    # are.
    var untitled = filter(UnsavedBuffers(), (_, nr) => IsUntitled(nr))
    if !empty(untitled)
      AskName(untitled[0], 'quit')
      return
    endif
    # ":wall" would complain that the empty ones have no name.
    for info in getbufinfo({bufmodified: 1})
      if IsEmptyUntitled(info.bufnr)
        setbufvar(info.bufnr, '&modified', false)
      endif
    endfor
    if many
      avim#quit#Request('save')
      return
    endif
    try
      wall
    catch
      error = substitute(v:exception, '^Vim(\a\+):', '', '')
    endtry
  endif
  var names = mapnew(UnsavedBuffers(), (_, nr) => ShortName(nr))
  var comments = avim#comment#Total()
  var lost = comments == 0 ? [] : avim#comment#LostText(comments)
  if how != 'discard' && !empty(names)
    if how == '' && avim#close#Open('Quit aVim', names, "avim#Quit('%s')", lost)
      return
    endif
    echohl ErrorMsg
    echomsg 'aVim: not saved: ' .. join(names, ', ') .. (error == '' ? '' : ' (' .. error .. ')')
    echohl None
    return
  endif
  # A later session asks a question of its own, one is enough.
  if how == '' && !avim#session#AsksToQuit()
    if avim#close#Open('Quit aVim?', [], "avim#Quit('%s')", lost)
      return
    endif
    if comments > 0
      CommentFailed('there are comments that are not sent, use :qall to quit')
      return
    endif
  endif
  # As if it was typed: a session asks before its worktree is removed.
  feedkeys(":qall!\<CR>", 'in')
enddef

# The names of the files that are not written, for the question of a quit of
# all sessions.
export def UnsavedNames(): list<string>
  return mapnew(UnsavedBuffers(), (_, nr) =>
        substitute(ShortName(nr), '[\x01-\x1f]', '?', 'g'))
enddef

# TRUE when there is text in a file that has no name yet.
export def HasUntitled(): bool
  return !empty(filter(UnsavedBuffers(), (_, nr) => IsUntitled(nr)))
enddef

# Write every file, without a question.  Why that failed, '' when all is
# written.
export def SaveAll(): string
  if HasUntitled()
    return 'Untitled needs a file name'
  endif
  for info in getbufinfo({bufmodified: 1})
    if IsEmptyUntitled(info.bufnr)
      setbufvar(info.bufnr, '&modified', false)
    endif
  endfor
  var error = ''
  try
    silent wall
  catch
    error = substitute(v:exception, '^Vim(\a\+):', '', '')
  endtry
  var left = UnsavedBuffers()
  if empty(left)
    return ''
  endif
  return 'not saved: ' .. join(mapnew(left, (_, nr) => ShortName(nr)), ', ')
        .. (error == '' ? '' : ' (' .. error .. ')')
enddef

# <Space>x: close the file with the cursor.  In another panel this does nothing.
def CloseCurrentTab()
  if bufnr() == winbufnr(win_ids.main)
    CloseTab()
  endif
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

# The full path of the file on the cursor line of an explorer, '' when there is
# none.
export def CursorFile(): string
  var item = CursorItem()
  if get(item, 'kind', '') != 'file'
    return ''
  endif
  var root = b:avim_view == 'diff' && git_root != '' ? git_root : getcwd()
  return root .. '/' .. item.path
enddef

# <CR> and <Space> in an explorer: open the file, or open or close the
# directory.
def Activate()
  var item = CursorItem()
  if empty(item)
    return
  endif
  if item.kind == 'session'
    avim#session#Attach(str2nr(item.path), true)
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

# The file or directory that is being renamed.
var rename_item: dict<any> = {}

# The buffer with the file "path", zero when there is none.
def FileBuffer(path: string): number
  for info in getbufinfo()
    if info.name != '' && fnamemodify(info.name, ':p') == path
      return info.bufnr
    endif
  endfor
  return 0
enddef

# What the file of buffer "nr" is called after "old" was renamed to "new", ''
# when that does not change it.
def MovedFile(nr: number, old: string, new: string): string
  # The second one is different when a directory in it is a link.
  for name in [getbufinfo(nr)[0].name, bufname(nr)]
    var path = name == '' ? '' : fnamemodify(name, ':p')
    var moved = path == '' ? '' : avim#rename#Moved(path, old, new)
    if moved != '' && (path == old || getbufvar(nr, '&buftype') == '')
      return moved
    endif
  endfor
  return ''
enddef

# The buffers with the file "path", or with a file below the directory "path".
def BuffersBelow(path: string): list<number>
  return getbufinfo()->mapnew((_, info) => info.bufnr)
        ->filter((_, nr) => MovedFile(nr, path, path) != '')
enddef

# The full path of "item" of the File Explorer, as in the names of the buffers.
def ItemPath(item: dict<any>): string
  var path = getcwd() .. '/' .. item.path
  return exists('+shellslash') && !&shellslash ? tr(path, '/', '\') : path
enddef

# Whether the file "path", or one below the directory "path", has changes that
# are not written.  Then tell to write them before "what".
def HasChanges(path: string, what: string): bool
  for nr in BuffersBelow(path)
    if getbufvar(nr, '&modified')
      echohl ErrorMsg
      echomsg 'aVim: write the changes in ' .. fnamemodify(bufname(nr), ':.')
            .. ' before ' .. what
      echohl None
      return true
    endif
  endfor
  return false
enddef

# <Space>r in the File Explorer: edit the name of the file or directory on the
# cursor line, where it is.
def AskRename()
  var item = CursorItem()
  if index(['file', 'dir'], get(item, 'kind', '')) == -1
    return
  endif
  var isdir = item.kind == 'dir'
  var path = ItemPath(item)
  # The buffers are read again under the new name, changes would be lost.
  if HasChanges(path, 'renaming ' .. (isdir ? item.path : 'it'))
    return
  endif
  rename_item = {path: path, dir: fnamemodify(item.path, ':h'), isdir: isdir,
    item: item.path}
  var icons = Icons()
  var icon = !isdir ? icons.file
        : get(open_dirs.files, item.path, false) ? icons.open : icons.dir
  var prefix = ' ' .. repeat(' ', count(item.path, '/')) .. icon .. ' '
  avim#rename#Start(win_getid(), line('.'), strlen(prefix) + 1,
        max([1, winwidth(0) - strdisplaywidth(prefix)]),
        fnamemodify(item.path, ':t'), isdir, RenameFile)
enddef

# Rename the file or directory of AskRename() to "name".  Returns why not, or
# ''.
def RenameFile(name: string): string
  var old = rename_item.path
  var isdir = rename_item.isdir
  var tail = fnamemodify(old, ':t')
  if name ==# tail
    return ''
  endif
  if name == '' || name == '.' || name == '..'
    return isdir ? 'type a directory name' : 'type a file name'
  endif
  if name =~ (has('win32') ? '[/\\]' : '/')
    return 'a name cannot have a path separator'
  endif
  var dir = fnamemodify(old, ':h')
  var new = strpart(old, 0, strlen(old) - strlen(tail)) .. name
  # Where case is ignored a change of case finds the file itself.
  if getftype(new) != ''
        && !(name ==? tail && index(readdir(dir), name) < 0)
    return name .. ' already exists'
  endif
  var bufs = BuffersBelow(old)
  # Buffers of files that are gone, the names are needed now.
  var others = filter(BuffersBelow(new), (_, nr) => index(bufs, nr) == -1)
  for nr in others
    if index(LiveTabs(), nr) != -1
      return (isdir ? ShortName(nr) .. ' in ' : '') .. name .. ' is open in a tab'
    endif
  endfor
  if isdir ? !isdirectory(old) : !filereadable(old) && getftype(old) != 'link'
    return tail .. ' is no longer there'
  endif
  # The swap files in a directory would move along, and be left behind there.
  # MS-Windows does not rename a directory that has an open file.
  var swapped = isdir ? WithSwap(bufs) : []
  SetSwap(swapped, false)
  if !Move(old, new)
    SetSwap(swapped, true)
    return 'cannot rename ' .. tail
  endif
  for nr in others
    execute 'bwipe! ' .. nr
  endfor
  var shown = winbufnr(win_ids.main)
  for nr in bufs
    if bufloaded(nr) || index(LiveTabs(), nr) != -1
      RenameBuffer(nr, MovedFile(nr, old, new))
    else
      # Its tab was closed, reading it would bring that back.
      execute 'bwipe! ' .. nr
    endif
  endfor
  ShowBuffer(shown)
  SetSwap(swapped, true)
  avim#comment#Rename(old, new)
  for nr in bufs
    avim#comment#Show(nr)
  endfor
  var path = rename_item.dir == '.' ? name : rename_item.dir .. '/' .. name
  if isdir
    MoveOpenDirs(rename_item.item, path)
  endif
  var key = (isdir ? 'dir:' : 'file:') .. path
  cursor_key.files = key
  timer_start(0, (_) => AfterRename(key))
  return ''
enddef

# Those of "bufs" that can have a swap file.
def WithSwap(bufs: list<number>): list<number>
  return filter(copy(bufs),
        (_, nr) => bufloaded(nr) && getbufvar(nr, '&swapfile'))
enddef

# Give "bufs" a swap file, or remove it.  There may be no place for it, that must
# not stop what is being done.
def SetSwap(bufs: list<number>, on: bool)
  for nr in bufs
    silent! setbufvar(nr, '&swapfile', on)
  endfor
enddef

# Rename "old" to "new", which does not exist.  Returns false when that fails.
def Move(old: string, new: string): bool
  try
    return rename(old, new) == 0
  catch
    # When the system refuses, rename() tries to copy.  Of a directory that
    # makes an empty file.
    if isdirectory(old) && getftype(new) == 'file' && getfsize(new) == 0
      delete(new)
    endif
  endtry
  return false
enddef

# What is open below the directory "old" stays open below "new".
def MoveOpenDirs(old: string, new: string)
  var moved: dict<bool> = {}
  for [path, isopen] in items(open_dirs.files)
    var to = avim#rename#Moved(path, old, new)
    if to != ''
      moved[to] = isopen
    elseif avim#rename#Moved(path, new, new) == ''
      moved[path] = isopen
    endif
  endfor
  open_dirs.files = moved
enddef

# Keep the tab of a renamed file: its buffer gets the new name and is read
# again, so that the filetype and the marked changes are those of that name.
# The buffer is left in the Main Panel.
def RenameBuffer(nr: number, new: string)
  var old = fnamemodify(getbufinfo(nr)[0].name, ':p')
  # Vim waits a second to tell that the file with the old name is gone.
  silent! ShowBuffer(nr)
  win_execute(win_ids.main, 'silent file ' .. fnameescape(new))
  # The file may be gone, then the buffer has the only copy.
  if filereadable(new)
    win_execute(win_ids.main, 'silent! edit!')
  endif
  # ":file" keeps the old name in a buffer of its own.
  var alt = FileBuffer(old)
  if alt > 0 && alt != nr && !buflisted(alt)
    execute 'bwipe! ' .. alt
  endif
  LoadHead(nr)
enddef

# Once the input is gone: show the new name and put the cursor on it.
def AfterRename(key: string)
  Refresh()
  RedrawView('files')
  var lnum = FindKey('files', key)
  if lnum > 0
    win_execute(win_ids.diff, 'cursor(' .. lnum .. ', 1)')
    MarkCursorLine()
  endif
  RedrawTabs()
enddef

export def RedrawFiles()
  RedrawView('files')
enddef

# The file or directory that the dialog of <Space><Del> is about, and what it is
# in the explorer.
var delete_path = ''
var delete_item = ''

# More files than this are not counted.
const MAX_COUNTED = 1000

# What the dialog says about what is lost with the directory "path".
def LostWith(path: string): list<string>
  if getftype(path) == 'link'
    return ['The directory it links to stays.']
  endif
  var count = 0
  var repo = false
  var todo = [path]
  while !empty(todo) && count <= MAX_COUNTED
    var dir = remove(todo, 0)
    var entries: list<dict<any>> = []
    try
      entries = readdirex(dir, '1', {sort: 'none'})
    catch
      # Not readable, then deleting it fails.
    endtry
    for e in entries
      if e.type == 'dir'
        add(todo, dir .. '/' .. e.name)
        # The explorer does not show it.
        repo = repo || e.name == '.git'
      else
        count += 1
      endif
    endfor
  endwhile
  var lost = count == 0 ? 'There are no files in it.'
        : count == 1 ? '1 file in it will be lost.'
        : count > MAX_COUNTED
        ? 'More than ' .. MAX_COUNTED .. ' files will be lost.'
        : count .. ' files in it will be lost.'
  return [lost] + (repo ? ['A git repository in it will be lost.'] : [])
enddef

# <Space><Del> in the File Explorer: ask, then delete the file or directory on
# the cursor line.
def AskDelete()
  var item = CursorItem()
  if index(['file', 'dir'], get(item, 'kind', '')) == -1
    return
  endif
  var isdir = item.kind == 'dir'
  var path = ItemPath(item)
  # They could not be written any more, without the directory.
  if isdir && HasChanges(path, 'deleting ' .. item.path)
    return
  endif
  delete_path = path
  delete_item = item.path
  var name = strtrans(fnamemodify(item.path, ':t'))
  if !(isdir ? avim#close#OpenDelete(name, "avim#DeleteFile('%s')",
        getftype(path) == 'link' ? 'This link is about to be deleted'
        : 'This directory will be deleted', LostWith(path))
        : avim#close#OpenDelete(name, "avim#DeleteFile('%s')"))
    echohl ErrorMsg
    echomsg 'aVim: the window is too small to ask, the '
          .. (isdir ? 'directory' : 'file') .. ' is not deleted'
    echohl None
  endif
enddef

# The answer "Delete" of that dialog.  A tab with the file, or with a file in
# the directory, is closed, unless it has changes that are not written: then
# that is the only copy of them.
export def DeleteFile(how: string)
  var path = delete_path
  delete_path = ''
  if how != 'delete' || path == ''
    return
  endif
  var isdir = isdirectory(path)
  # Looked up while the files are there, a link is not found afterwards.  A file
  # that was gone already is only in its tab.
  var bufs = BuffersBelow(path)
  var open: dict<string> = {}
  for nr in LiveTabs()[1 : ]
    var name = index(bufs, nr) == -1 ? '' : MovedFile(nr, path, path)
    if name != '' && getftype(name) != ''
      open[nr] = name
    endif
  endfor
  # MS-Windows does not delete a directory that has an open file.
  var swapped = isdir ? WithSwap(bufs) : []
  SetSwap(swapped, false)
  # Only with "rf" a directory is deleted.  Of a link only the link is.
  if (isdir ? delete(path, 'rf') : delete(path)) != 0
    echohl ErrorMsg
    echomsg 'aVim: cannot delete ' .. (isdirectory(path) ? 'all of ' : '') .. path
    echohl None
  endif
  # When it failed some of the files in a directory can be gone.
  var gone = keys(filter(open, (_, name) => getftype(name) == ''))
        ->map((_, nr) => str2nr(nr))
        ->filter((_, nr) => !getbufvar(nr, '&modified'))
  var live = LiveTabs()
  var idx = index(live, winbufnr(win_ids.main))
  if index(gone, get(live, idx)) != -1
    # The nearest tab on the left that stays, the first one always does.
    while index(gone, live[idx]) != -1
      idx -= 1
    endwhile
    silent! ShowBuffer(live[idx])
  endif
  for nr in gone
    filter(tabs, (_, n) => n != nr)
    execute 'bdelete ' .. nr
  endfor
  SetSwap(filter(swapped, (_, nr) => bufloaded(nr)), true)
  avim#comment#Forget(path)
  if isdir && !isdirectory(path)
    # A new directory with this name starts closed.
    filter(open_dirs.files,
          (dir, _) => avim#rename#Moved(dir, delete_item, delete_item) == '')
  endif
  RedrawTabs()
  Refresh()
  RedrawView('files')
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
  # While the terminal is hidden this is the corner that shows the mode.
  &l:statusline = MainStatusline()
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
  # A mapping of the user's own stays.
  if maparg('u', 'n') == ''
    nnoremap <buffer> <silent> <expr> u UndoKey()
  endif
  if maparg('<Space>r', 'n') == ''
    nnoremap <buffer> <silent> <Space>r <ScriptCmd>AskComment()<CR>
  endif
  avim#comment#Show(nr)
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
      # The buffer has the text without the BOM and in 'encoding'.
      if getbufvar(nr, '&bomb') && !empty(head)
        head[0] = substitute(head[0], '^\%xef\%xbb\%xbf\|^\%ufeff', '', '')
      endif
      var fenc = getbufvar(nr, '&fileencoding')
      if fenc != '' && fenc != &encoding
        map(head, (_, l) => iconv(l, fenc, &encoding))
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
  avim#comment#Show(nr)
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
  RedrawView('sessions')
  RedrawTabs()
  CompLayout()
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

# The change that the cursor is on when it is in line "lnum" of the current
# buffer, as an item of diff(), {} when there is none.  Lines that were only
# removed are not in the buffer: that change is on the line where <S-Down> goes.
def ChangeAt(lnum: number): dict<any>
  var head = get(b:, 'avim_head', [])
  # Without lines in HEAD, such as for a new file, there is nothing to go back
  # to.
  if empty(head)
    return {}
  endif
  var lines = getline(1, '$')
  for h in diff(head, lines, {output: 'indices'})
    var first = min([h.to_idx + 1, len(lines)])
    if lnum >= first && lnum <= max([first, h.to_idx + h.to_count])
      return {
        first: h.to_idx + 1,
        old: head->slice(h.from_idx, h.from_idx + h.from_count),
        new: lines->slice(h.to_idx, h.to_idx + h.to_count),
      }
    endif
  endfor
  return {}
enddef

# "u" in a file: on a change it asks whether to undo that, elsewhere it is the
# undo of Vim.  Also when there are changes that are not written: what was just
# typed is a change as well, and "u" has to take that back.  And with a count
# and in a register that is executed.
def UndoKey(): string
  if &modified || v:count > 0 || reg_executing() != '' || !&modifiable
        || empty(ChangeAt(line('.')))
    return 'u'
  endif
  return "\<Cmd>call avim#AskUndoChange()\<CR>"
enddef

# The change that the dialog is about, with the buffer it is in.
var undo_change: dict<any> = {}

def UndoFailed(text: string)
  echohl WarningMsg
  echomsg 'aVim: ' .. text
  echohl None
enddef

# The agent may have written the file after it was opened.  Load it again then.
# Returns TRUE when it did.  Only for a buffer that is not modified.
def LoadNewer(): bool
  var tick = b:changedtick
  # "autoread", "noautoread", or "--autoread" when it has no local value.
  var save = trim(execute('setlocal autoread?'))
  setlocal autoread
  execute 'silent! checktime ' .. bufnr()
  execute 'setlocal ' .. (save =~ '^--' ? 'autoread<' : save)
  if b:changedtick == tick
    return false
  endif
  MarkDiffs(bufnr())
  RedrawTabs()
  return true
enddef

export def AskUndoChange()
  if &modified
    return
  endif
  if LoadNewer()
    UndoFailed('the file was changed by another program and is loaded again')
    return
  endif
  var change = ChangeAt(line('.'))
  if empty(change)
    return
  endif
  var count = len(change.new)
  var last = change.first + count - 1
  var text = count > 1 ? $'changes in lines {change.first}-{last}'
        : count == 1 ? $'changes in line {last}'
        : change.first > line('$') ? $'deletion below line {line("$")}'
        : $'deletion above line {change.first}'
  undo_change = extend(change, {buf: bufnr(), lnum: line('.')})
  if !avim#close#Open($'Undo {text}?', [], "avim#UndoChange('%s')")
    UndoFailed('the window is too small to ask, nothing is undone')
  endif
enddef

# The answer Yes of that dialog.  Put back the lines of HEAD.
export def UndoChange(how: string)
  var change = undo_change
  undo_change = {}
  if how != 'yes' || empty(change) || bufnr() != change.buf || &modified
    return
  endif
  # The agent works on, what was asked about may be gone.
  LoadNewer()
  var now = ChangeAt(change.lnum)
  if empty(now) || now.first != change.first || now.old != change.old
        || now.new != change.new
    UndoFailed('the file changed in the meantime, nothing is undone')
    return
  endif
  var last = change.first + len(change.new) - 1
  # First add and then delete, the buffer is never empty.
  append(last, change.old)
  if last >= change.first
    deletebufline('', change.first, last)
  endif
  cursor(min([change.first, line('$')]), 1)
  MarkDiffs(bufnr())
  # What is on disk is what the agent sees and what is committed.
  try
    silent write
    echomsg 'aVim: undone and saved'
  catch
    UndoFailed('undone, not saved: ' .. substitute(v:exception, '^Vim(\a\+):', '', ''))
  endtry
  RedrawTabs()
  Refresh()
enddef

# Comments for the agent {{{1

# The most that is given to the agent at once.  The compositor takes 65536
# bytes of keys.
const MAX_PROMPT = 60000

def CommentFailed(text: string)
  echohl WarningMsg
  echomsg 'aVim: ' .. text
  echohl None
enddef

# The directory that the agent runs in.
def AgentDir(): string
  return start_dir == '' ? getcwd(-1) : start_dir
enddef

# <Space>r in a file: type a comment on the cursor line, or change it.
def AskComment()
  var nr = bufnr()
  if bufname(nr) == ''
    CommentFailed('save the file first, the agent cannot find it without a name')
    return
  endif
  # The cursor may be on another line then.
  if !&modified && LoadNewer()
    CommentFailed('the file was changed by another program and is loaded again')
    return
  endif
  # Lines that were only removed are not in the buffer, the comment on this
  # line is about them as well.
  var change = ChangeAt(line('.'))
  var removed: list<string> = empty(change) || !empty(change.new) ? [] : change.old
  if !avim#comment#Open(nr, line('.'), removed, AgentDir())
    CommentFailed('the window is too small to type a comment')
  endif
enddef

# The dialog was closed with a button, the comment was kept or is gone.
export def CommentAnswer(how: string)
  avim#comment#Show(bufnr())
  if how == 'send'
    SendComments()
  endif
enddef

# Put all the comments in the prompt of the agent and go there.  <Enter> is for
# the user: the agent could be asking for a permission.
def SendComments()
  var prompt = avim#comment#Prompt(AgentDir())
  if prompt == ''
    return
  endif
  if !AgentRunning()
    CommentFailed('no agent is running, the comments are kept')
    return
  endif
  if strlen(prompt) > MAX_PROMPT
    CommentFailed('too much text to send at once, the comments are kept')
    return
  endif
  var agent = tabs[0]
  ShowBuffer(agent)
  Goto('main')
  if CompOpen()
    agent_paste = "\e[200~" .. prompt .. "\e[201~"
    EnterAgentInput()
    agent_paste = ''
    if !helper_input
      CommentFailed('the agent does not answer, the comments are kept')
      return
    endif
  else
    # Vim leaves out the start and the end when the program did not ask for
    # them.
    term_sendkeys(agent, "\<PasteStart>" .. prompt .. "\<PasteEnd>")
    feedkeys('i', 'n')
  endif
  avim#comment#Clear()
enddef

# Colors {{{1

def SetupHighlight()
  # The palette is in autoload/avim/colors.vim, with the colors that a terminal
  # theme cannot change.
  avim#colors#DefineUI()
  avim#shadow#Redefine()
enddef

def SetupBorders()
  var hbar = &encoding == 'utf-8' ? '─' : '-'
  var vbar = &encoding == 'utf-8' ? '│' : '|'
  &fillchars = 'stl:' .. hbar .. ',stlnc:' .. hbar .. ',vert:' .. vbar
  &laststatus = 2

  # The ribbon: a tab page line that is always there.
  &showtabline = 2
  # A session name is a branch name, which can have a "%" in it.
  var ribbon = substitute(avim#session#Ribbon(), '%', '%%', 'g')
  &tabline = '%#AvimRibbon# ' .. ribbon .. ' %#AvimRibbon#%='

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
  if (helper_input || shell_input) && m == mode()
    return ['Input Mode', 'AvimModeInput']
  endif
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

# At the hit-enter prompt and the more prompt drawing the screen would take
# away the messages that the prompt is for.
def AtPrompt(): bool
  return mode(1) =~ '^r'
enddef

augroup AvimRedraw
augroup END

# Draw the status lines, for a caller that can be a callback: when a prompt is
# there wait until it is gone.
def RedrawStatus()
  if AtPrompt()
    autocmd! AvimRedraw SafeState * ++once redrawstatus!
  else
    redrawstatus!
  endif
enddef

def OnModeChanged()
  current_mode = get(v:event, 'new_mode', mode())
  RedrawStatus()
  CompFocus()
  SyncCursor()
enddef

# The cursor is shown in a file, while the user is typing or selecting, and on
# the command line.  Standard Mode hides it in the panels.  A dialog that
# already cleared 't_ve' keeps that sequence until it puts the saved one back.
var saved_t_ve = ''
var cursor_seq_saved = false
var standard_hid_cursor = false
# What CursorWanted() was when SyncCursor() was last called.  Not everything
# that changes it has an event, the end of the hit-enter prompt does not.
var cursor_wanted = false

# Whether the current window shows a file, also a new one or a help file, and
# not a panel, an explorer or the choice of a harness.
def InFile(): bool
  return index(['', 'acwrite', 'nowrite', 'help'], &buftype) >= 0
enddef

def CursorWanted(): bool
  var m: string

  if helper_input || shell_input || InFile()
    return true
  endif
  m = mode(1)
  # Insert, Replace, Terminal-Job, the command line, hit-enter, and a shell
  # command.  The command line is labeled Standard Mode, and typing there
  # still needs the cursor.
  if m =~# '^[iRtcr!]'
    return true
  endif
  if m =~# "^[vVsS\<C-V>\<C-S>]"
    return true
  endif
  return false
enddef

# Hide the host cursor in Standard Mode, and show it again for a file, Input
# Mode, Select Mode, and the command line.  The compositor paints the shell even
# while that panel is unfocused, and that paint would show the cursor again
# unless it is told to keep it hidden.  Without "now" the change is seen when
# Vim draws the screen the next time, changing 't_ve' makes it do that.  This
# is for a change of windows, more of them can follow before it is complete.
export def SyncCursor(now: bool = true)
  cursor_wanted = CursorWanted()
  if !cursor_seq_saved
    saved_t_ve = &t_ve
    cursor_seq_saved = true
  endif

  if &t_ve == '' && !standard_hid_cursor
    CompSend(CursorWanted() ? 'CURSOR show' : 'CURSOR hide')
    return
  endif

  if CursorWanted()
    if standard_hid_cursor
      &t_ve = saved_t_ve
      standard_hid_cursor = false
      if AtPrompt()
        echoraw(saved_t_ve)
      elseif now
        redraw
      endif
    endif
    CompSend('CURSOR show')
  else
    if !standard_hid_cursor || &t_ve != ''
      if &t_ve != ''
        saved_t_ve = &t_ve
      endif
      &t_ve = ''
      standard_hid_cursor = true
      if now
        redraw
      endif
    endif
    CompSend('CURSOR hide')
  endif
enddef

# Do not leave the terminal without a cursor when aVim exits.
def RestoreCursor()
  if standard_hid_cursor
    &t_ve = saved_t_ve
    standard_hid_cursor = false
    echoraw(saved_t_ve)
  endif
enddef

def FlushHelperShadows()
  # CmdlineLeave still reports command-line mode.  Repaint after it closes.
  timer_start(0, (_) => {
    for panel in ['main', 'term']
      if shadows[panel].pending
        TakeShadow(panel)
      endif
    endfor
    # A helper callback while the command line is open can leave the typed
    # command on the screen.  Repaint when that row is empty or still shows
    # the command, and leave an :echo or :pwd message alone.
    var row = trim(screenstring(&lines, 1))
    var last = histget(':', -1)
    if !AtPrompt() && (row == '' || row == ':' || row == last
          || row == ':' .. last
          || (last != '' && stridx(row, ':' .. last) >= 0))
      redraw!
    endif
    # CmdlineLeave still reports command-line mode.  Hide the cursor again
    # once that mode has ended.
    SyncCursor()
  })
enddef

# The 'statusline' text for the label, with the border around it.  "m" is for
# testing, it is the mode in mode() format.
export def ModeLabel(m: string = ''): string
  var bar = &encoding == 'utf-8' ? '──' : '--'
  var [name, group] = ModeName(m == '' ? ((helper_input || shell_input) ? 't' : current_mode) : m)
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
  # A run that was never answered is given up on, see RunGit().  So is one for
  # another directory.
  if git_busy && git_cwd == getcwd()
        && reltimefloat(reltime(git_started)) * 1000 < 2 * GIT_TIMEOUT
    return
  endif
  git_busy = true
  git_started = reltime()
  git_cwd = getcwd()
  git_run += 1
  var run = git_run
  if !RunGit(['status', '--porcelain=v1', '--branch', '--untracked-files=all',
        '--no-renames'], (status: list<string>) => OnStatus(run, status), git_cwd)
    git_busy = false
    Show({error: 'git not found'})
  endif
enddef

def OnStatus(run: number, status: list<string>)
  if run != git_run
    return
  endif
  if empty(status)
    # No "## branch" header: not a git repository (or no git).
    git_busy = false
    git_root = ''
    Show({error: 'Not a git repository'})
    return
  endif
  # Fails in a repository without commits, then there are no counts.
  if !RunGit(['diff', 'HEAD', '--numstat', '--no-renames'],
        (numstat: list<string>) => OnNumstat(run, status, numstat), git_cwd)
    OnNumstat(run, status, [])
  endif
enddef

def OnNumstat(run: number, status: list<string>, numstat: list<string>)
  if run != git_run
    return
  endif
  var data = ParseGit(status, numstat)
  if git_root != '' && git_root_cwd == git_cwd
    git_busy = false
    Show(data)
    return
  endif
  # Need the top directory to find the files, once for each directory.
  if !RunGit(['rev-parse', '--show-toplevel'], (out: list<string>) => {
    if run != git_run
      return
    endif
    git_busy = false
    git_root = empty(out) ? '' : out[0]
    git_root_cwd = git_cwd
    Show(data)
  }, git_cwd)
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

# What the agent of session "r" does, as a segment.  The shapes differ, the row
# with the cursor has one color.  Nothing when it is not known.
def AgentMark(r: dict<any>): list<list<string>>
  if r.agent < 0
    return []
  endif
  var marks = &encoding == 'utf-8' ? ['○', ' ', '»', '●'] : ['-', ' ', '>', '!']
  var types = ['AvimDir', '', 'AvimAdd', 'AvimMod']
  return [[' ', ''], [get(marks, r.agent, ' '), get(types, r.agent, '')]]
enddef

# The changes in session "r": lines added and deleted, files not tracked.
def SessionCounts(r: dict<any>): list<list<string>>
  var segs: list<list<string>> = []
  if r.added > 0 || r.deleted > 0
    segs = [[' ', ''], ['+' .. r.added, 'AvimAdd'], [' ', ''], ['-' .. r.deleted, 'AvimDel']]
  endif
  if r.fresh > 0
    extend(segs, [[' ', ''], ['?' .. r.fresh, 'AvimNew']])
  endif
  return segs
enddef

# The lines of the Session Explorer, "*" marks this session.
def RenderSessions(width: number): list<any>
  var sessions = avim#session#Rows()
  var rows: list<list<any>> = []
  add(rows, Row([[' Session Explorer', 'AvimTitle'], [' (' .. len(sessions) .. ')', 'AvimDir']],
        [], width))
  add(rows, ['', []])
  if empty(sessions)
    add(rows, Row([[' No sessions', 'AvimDir']], [], width))
  endif
  for r in sessions
    var counts = SessionCounts(r)
    var mark = AgentMark(r)
    # The name is what tells the sessions apart: without room for both, the
    # counts are left out.
    var room = width - 5 - SegWidth(mark) - strdisplaywidth(r.name)
    var fits = SegWidth(counts) <= room
    add(rows, add(Row([[r.on ? ' * ' : '   ', ''], [r.name, '']],
          (fits ? counts : []) + mark, width),
          {kind: 'session', path: string(r.id), name: r.name, accent: r.accent,
            cut: !fits || room < 0, counts: mapnew(counts, (_, s) => s[0])->join('')}))
  endfor
  return Flatten(rows, width)
enddef

def Show(data: dict<any>)
  var changed = data != last_data
  last_data = data
  RedrawView('diff')
  # the branch is in the status line
  RedrawStatus()
  if changed
    ReportStatus()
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
  for p in prop_list(1, {bufnr: buf, end_lnum: -1})
    if p.type =~# '^AvimSelected'
      prop_remove({type: p.type, bufnr: buf, all: true})
    endif
  endfor
  if text != ''
    var type = !focused ? 'AvimSelectedNC' : buf == left_bufs.sessions
        ? SessionRowType(get(view_items.sessions, string(lnum), {}))
        : 'AvimSelected'
    prop_add(lnum, 1, {bufnr: buf, length: strlen(text), type: type})
  endif
  setbufvar(buf, '&modifiable', false)
enddef

# The row under the cursor of the Session Explorer has the color of its
# session, the brand green for Session 1, which has no accent.  In Session 1
# its own row is left to "AvimSelected", which a color scheme can set.
def SessionRowType(item: dict<any>): string
  if empty(item) || (item.accent == '' && empty($AVIM_SESSION_ACCENT))
    return 'AvimSelected'
  endif
  var type = 'AvimSelected' .. item.path
  var hex = item.accent =~# '^#\x\{6\}$' ? item.accent : '#b7c83d'
  execute 'highlight ' .. type .. ' guifg=#04200a guibg=' .. hex
        .. ' ctermfg=16 ctermbg=' .. avim#colors#AccentCterm(item.accent)
        .. ' cterm=bold gui=bold'
  if empty(prop_type_get(type))
    prop_type_add(type, {highlight: type, priority: 100})
  endif
  return type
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
  # The name that is typed lies over its line, the lines must not move.
  if view == 'files' && avim#rename#IsOpen()
    return
  endif
  # The File Explorer reads the disk: not when nobody sees it.  It and the
  # Session Explorer are drawn when they are shown, see ShowView().
  if view != 'diff' && winbufnr(win_ids.diff) != left_bufs[view]
    return
  endif
  var info = getwininfo(win_ids.diff)[0]
  var width = info.width - info.textoff
  var rendered = view == 'diff' ? RenderDiff(last_data, width)
        : view == 'files' ? RenderFiles(width) : RenderSessions(width)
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
