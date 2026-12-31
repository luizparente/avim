" Tests for aVim sessions.

source util/check.vim
CheckFeature terminal
CheckUnix
CheckExecutable git

func SetUp()
  let g:avim_save_accent = getenv('AVIM_SESSION_ACCENT')
  " Load the scripts before a test changes directory.  'runtimepath' is relative.
  call avim#session#Ribbon()
  call avim#colors#ResetAccent()
endfunc

func TearDown()
  silent! call avim#session#Reset()
  silent! call avim#colors#ResetAccent()
  call setenv('AVIM_SESSION_ACCENT', g:avim_save_accent)
endfunc

" The parent starts a compositor, and that process starts the editor.
func Test_avim_session_compositor()
  CheckLinux
  CheckFeature terminal
  let repo = s:Repo()
  let buf = 0
  try
    let buf = s:Start(repo)
    call WaitForAssert({-> assert_match('aVim', term_getline(buf, 1))}, 20000)
    let parent = s:Parent(buf)
    if parent <= 1
      call assert_report('no parent')
      return
    endif
    let kids = s:Kids(parent)
    call assert_equal(1, len(kids), string(s:kid_dump))
    let editor = 0
    for stpath in glob('/proc/[0-9]*/status', 0, 1)
      let pid = str2nr(matchstr(stpath, '/proc/\zs\d\+'))
      if pid <= 1
        continue
      endif
      let ppid = 0
      try
        for line in readfile(stpath)
          if line =~# '^PPid:'
            let ppid = str2nr(matchstr(line, '\d\+'))
            break
          endif
        endfor
      catch
        continue
      endtry
      if ppid == kids[0] && s:Cmdline(pid) =~# '--avim-session'
        let editor = pid
        break
      endif
    endfor
    call assert_true(editor > 1, 'compositor ' .. kids[0] .. ' has no editor')
    call assert_match('aVim', term_getline(buf, 1))
    " Resize has to reach the editor through the compositor.
    " Diff Explorer is already painted, so that match can succeed on the
    " frame where the resize has pushed its title onto the Agent row.
    call term_setsize(buf, 30, 120)
    call WaitForAssert({-> assert_match('Agent', term_getline(buf, 2))}, 10000)
    call WaitForAssert({-> assert_match('Diff Explorer', s:Screen(buf))}, 10000)
    call assert_equal([30, 120], term_getsize(buf))
    call assert_match('aVim', term_getline(buf, 1))
    call assert_match('Agent', term_getline(buf, 2))
  finally
    call s:Stop(buf, repo)
  endtry
endfunc

" The compositor starts an Agent helper, and the Main Panel shows its screen.
func Test_avim_session_agent_helper()
  CheckLinux
  CheckFeature terminal
  let repo = s:Repo()
  let buf = 0
  try
    let $VIMRUNTIME = fnamemodify($VIMRUNTIME, ':p')
    let buf = term_start([fnamemodify(GetVimProg(), ':p'), '-u', 'NORC', '-N', '-U', 'NONE', '-i', 'NONE',
          \ '--cmd', 'set t_u7=',
          \ '--cmd', 'let g:avim_harness = "echo HELPER-PROBE; exec sleep 9999"'], #{
          \ cwd: repo,
          \ term_rows: 24,
          \ term_cols: 100,
          \ })
    call WaitForAssert({-> assert_match('aVim', term_getline(buf, 1))}, 20000)
    call WaitForAssert({-> assert_match('HELPER-PROBE', s:Screen(buf))}, 20000)
    let parent = s:Parent(buf)
    if parent <= 1
      call assert_report('no parent')
      return
    endif
    let kids = s:Kids(parent)
    call assert_equal(1, len(kids), string(s:kid_dump))
    let agent = 0
    for stpath in glob('/proc/[0-9]*/status', 0, 1)
      let pid = str2nr(matchstr(stpath, '/proc/\zs\d\+'))
      if pid <= 1
        continue
      endif
      let ppid = 0
      try
        for line in readfile(stpath)
          if line =~# '^PPid:'
            let ppid = str2nr(matchstr(line, '\d\+'))
            break
          endif
        endfor
      catch
        continue
      endtry
      if ppid == kids[0] && s:Cmdline(pid) =~# '--avim-agent'
        let agent = pid
        break
      endif
    endfor
    call assert_true(agent > 1, 'compositor ' .. kids[0] .. ' has no agent helper')
    call term_sendkeys(buf, 'i')
    call WaitForAssert({-> assert_match('Input Mode', s:Screen(buf))}, 10000)
    call WaitForAssert({-> assert_match('HELPER-PROBE', s:Screen(buf))}, 10000)
    call term_sendkeys(buf, "\<C-]>")
    call WaitForAssert({-> assert_match('Standard Mode', s:Screen(buf))}, 10000)
    call WaitForAssert({-> assert_match('HELPER-PROBE', s:Screen(buf))}, 10000)
    call assert_match('Diff Explorer', s:Screen(buf))
  finally
    call s:Stop(buf, repo)
  endtry
endfunc

" Out of Input Mode the Agent and the Built-In Terminal are copies in buffers.
" Each has the colors of its helper while it has the cursor, and is grey
" without it.
func Test_avim_session_standard_mode_colors()
  CheckLinux
  CheckFeature terminal
  CheckFeature termguicolors
  let repo = s:Repo()
  let buf = 0
  try
    let $VIMRUNTIME = fnamemodify($VIMRUNTIME, ':p')
    call writefile(['printf ''\033[38;2;224;108;117mAGENT-RED\033[0m\n''',
          \ 'exec sleep 9999'], repo .. '/agent.sh')
    let buf = term_start([fnamemodify(GetVimProg(), ':p'), '-u', 'NORC', '-N', '-U', 'NONE', '-i', 'NONE',
          \ '--cmd', 'set t_u7= termguicolors',
          \ '--cmd', 'let g:avim_harness = "sh agent.sh"'], #{
          \ cwd: repo,
          \ term_rows: 24,
          \ term_cols: 100,
          \ })
    call WaitForAssert({-> assert_equal('#e06c75', s:WordFg(buf, 'AGENT-RED'))}, 20000)

    " to the Built-In Terminal, where the shell prints in a color
    call term_sendkeys(buf, "\t")
    call WaitForAssert({-> assert_equal('#6c6c6c', s:WordFg(buf, 'AGENT-RED'))}, 10000)
    call term_sendkeys(buf, 'i')
    call WaitForAssert({-> assert_match('Input Mode', s:Screen(buf))}, 10000)
    " printf puts the word together, the command line does not match
    call term_sendkeys(buf, "clear; printf '\\033[38;2;152;195;121m%s-GREEN\\033[0m\\n' SHELL\r")
    call WaitForAssert({-> assert_equal('#98c379', s:WordFg(buf, 'SHELL-GREEN'))}, 10000)
    call term_sendkeys(buf, "\<C-]>")
    call WaitForAssert({-> assert_match('Standard Mode', s:Screen(buf))}, 10000)
    call WaitForAssert({-> assert_equal('#98c379', s:WordFg(buf, 'SHELL-GREEN'))}, 10000)
    call assert_equal('#6c6c6c', s:WordFg(buf, 'AGENT-RED'))

    " to the Diff Explorer, both are grey
    call term_sendkeys(buf, "\t")
    call WaitForAssert({-> assert_equal('#6c6c6c', s:WordFg(buf, 'SHELL-GREEN'))}, 10000)
    call assert_equal('#6c6c6c', s:WordFg(buf, 'AGENT-RED'))
  finally
    call s:Stop(buf, repo)
  endtry
endfunc

" The foreground of the first cell of "word" on the screen of terminal "buf",
" "" when it is not there.
func s:WordFg(buf, word)
  call term_wait(a:buf)
  for row in range(1, term_getsize(a:buf)[0])
    let cells = term_scrape(a:buf, row)
    let line = join(map(copy(cells), 'v:val.chars'), '')
    let at = stridx(line, a:word)
    if at >= 0
      return cells[charidx(line, at)].fg
    endif
  endfor
  return ''
endfunc

" Selecting a harness that draws box characters must leave the helper alive.
" The helper used to crash on the first non-ASCII cell, and the Agent panel
" stayed blank.
func Test_avim_session_picker_boxdraw()
  CheckFeature terminal
  let repo = s:Repo()
  let bin = tempname()
  let buf = 0
  let save_path = $PATH
  try
    call mkdir(bin, 'p')
    call writefile(['#!/bin/sh', 'printf ''\342\224\200\342\224\200 BOX-OK\n''', 'exec sleep 9999'], bin .. '/claude')
    call setfperm(bin .. '/claude', 'rwxr-xr-x')
    let $PATH = bin .. ':' .. $PATH
    let $VIMRUNTIME = fnamemodify($VIMRUNTIME, ':p')
    let buf = term_start([fnamemodify(GetVimProg(), ':p'), '-u', 'NORC', '-N', '-U', 'NONE', '-i', 'NONE',
          \ '--cmd', 'set t_u7='], #{
          \ cwd: repo,
          \ term_rows: 24,
          \ term_cols: 100,
          \ })
    call WaitForAssert({-> assert_match('Choose the agent harness', s:Screen(buf))}, 20000)
    call term_sendkeys(buf, '1')
    call WaitForAssert({-> assert_match('BOX-OK', s:Screen(buf))}, 20000)
    call assert_match("\u2500\u2500 BOX-OK", s:Screen(buf))
  finally
    let $PATH = save_path
    call s:Stop(buf, repo)
    call delete(bin, 'rf')
  endtry
endfunc

" The compositor starts a shell helper for the Built-In Terminal.
func Test_avim_session_shell_helper()
  CheckLinux
  CheckFeature terminal
  let repo = s:Repo()
  let buf = 0
  try
    let $VIMRUNTIME = fnamemodify($VIMRUNTIME, ':p')
    let buf = term_start([fnamemodify(GetVimProg(), ':p'), '-u', 'NORC', '-N', '-U', 'NONE', '-i', 'NONE',
          \ '--cmd', 'set t_u7=',
          \ '--cmd', 'let g:avim_harness = "echo HELPER-PROBE; exec sleep 9999"'], #{
          \ cwd: repo,
          \ term_rows: 24,
          \ term_cols: 100,
          \ })
    call WaitForAssert({-> assert_match('aVim', term_getline(buf, 1))}, 20000)
    call WaitForAssert({-> assert_match('HELPER-PROBE', s:Screen(buf))}, 20000)
    let parent = s:Parent(buf)
    if parent <= 1
      call assert_report('no parent')
      return
    endif
    let kids = s:Kids(parent)
    call assert_equal(1, len(kids), string(s:kid_dump))
    let helpers = 0
    for stpath in glob('/proc/[0-9]*/status', 0, 1)
      let pid = str2nr(matchstr(stpath, '/proc/\zs\d\+'))
      if pid <= 1
        continue
      endif
      let ppid = 0
      try
        for line in readfile(stpath)
          if line =~# '^PPid:'
            let ppid = str2nr(matchstr(line, '\d\+'))
            break
          endif
        endfor
      catch
        continue
      endtry
      if ppid == kids[0] && s:Cmdline(pid) =~# '--avim-agent'
        let helpers += 1
      endif
    endfor
    call assert_equal(2, helpers, 'compositor ' .. kids[0] .. ' needs agent and shell helpers')
    " Tab from the Main Panel lands on the Built-In Terminal in Standard Mode.
    call term_sendkeys(buf, "\<Tab>")
    call WaitForAssert({-> assert_match('Standard Mode', s:Screen(buf))}, 10000)
    call term_sendkeys(buf, 'i')
    call WaitForAssert({-> assert_match('Input Mode', s:Screen(buf))}, 10000)
    " A later focus event used to drop the shell back to Standard Mode.
    sleep 200m
    call assert_match('Input Mode', s:Screen(buf))
    call term_sendkeys(buf, "echo SHELL-KEYS-OK\<CR>")
    call WaitForAssert({-> assert_match('SHELL-KEYS-OK', s:Screen(buf))}, 10000)
    call term_sendkeys(buf, "\<Esc>")
    call WaitForAssert({-> assert_match('Standard Mode', s:Screen(buf))}, 10000)
    call WaitForAssert({-> assert_match('SHELL-KEYS-OK', s:Screen(buf))}, 10000)
    call assert_match('Diff Explorer', s:Screen(buf))
    call assert_match('HELPER-PROBE', s:Screen(buf))
    call term_sendkeys(buf, "\<C-\>\<C-N>:toggleterminal\<CR>")
    call WaitForAssert({-> assert_notmatch('SHELL-KEYS-OK', s:Screen(buf))}, 10000)
    call WaitForAssert({-> assert_notmatch('toggleterminal', s:Screen(buf))}, 10000)
    call term_sendkeys(buf, "\<C-\>\<C-N>:toggleterminal\<CR>")
    call WaitForAssert({-> assert_match('SHELL-KEYS-OK', s:Screen(buf))}, 10000)
  finally
    call s:Stop(buf, repo)
  endtry
endfunc

" A popup is drawn by the editor.  The shell overlay must not paint over it.
func Test_avim_session_popup_covers_shell()
  CheckLinux
  CheckFeature terminal
  let repo = s:Repo()
  let buf = 0
  let shell = repo .. '/avim-shell'
  try
    call writefile(['#!/bin/sh', 'printf "SHELL-MARK\n"', 'exec sleep 9999'], shell)
    call setfperm(shell, 'rwxr-xr-x')
    let $VIMRUNTIME = fnamemodify($VIMRUNTIME, ':p')
    let buf = term_start([fnamemodify(GetVimProg(), ':p'), '-u', 'NORC', '-N', '-U', 'NONE', '-i', 'NONE',
          \ '--cmd', 'set t_u7='], #{
          \ cwd: repo,
          \ env: #{SHELL: shell},
          \ term_rows: 24,
          \ term_cols: 100,
          \ })
    call WaitForAssert({-> assert_match('aVim', term_getline(buf, 1))}, 20000)
    call WaitForAssert({-> assert_match('SHELL-MARK', s:Screen(buf))}, 20000)
    let row = 0
    for lnum in range(1, 24)
      if term_getline(buf, lnum) =~# 'SHELL-MARK'
        let row = lnum
        break
      endif
    endfor
    call assert_true(row > 1, 'shell row')
    " The text is wider than the terminal window, so it covers the shell
    " line.  The live overlay used to paint the prompt on top of it.
    let text = 'POPUP-COVER' .. repeat('X', 80)
    call term_sendkeys(buf, ":call popup_create(['" .. text .. "'], {'line': " .. row .. ", 'col': 1, 'minwidth': 100, 'minheight': 3, 'zindex': 400})\<CR>")
    call WaitForAssert({-> assert_match('POPUP-COVER', s:Screen(buf))}, 10000)
    call WaitForAssert({-> assert_notmatch('SHELL-MARK', s:Screen(buf))}, 10000)
    " The shell keeps painting after the dialog is up.  A one-frame cover
    " is not enough: the prompt must still be gone once that paint lands.
    sleep 400m
    call assert_match('POPUP-COVER', s:Screen(buf))
    call assert_notmatch('SHELL-MARK', s:Screen(buf))
  finally
    call s:Stop(buf, repo)
  endtry
endfunc

func s:Frames(buf)
  let found = {}
  for line in split(s:Screen(a:buf), "\n")
    let idx = 0
    while 1
      let match = matchstr(line, 'FRAME \d\+', idx)
      if match == ''
        break
      endif
      let found[match] = 1
      let idx = stridx(line, match, idx) + strlen(match)
    endwhile
  endfor
  return keys(found)
endfunc

func s:Find(buf, text)
  let height = term_getsize(a:buf)[0]
  for lnum in range(1, height)
    let line = term_getline(a:buf, lnum)
    let col = stridx(line, a:text)
    if col >= 0
      " stridx() is a byte index.  Mouse cells use display columns.
      return [lnum, strdisplaywidth(strpart(line, 0, col)) + 1]
    endif
  endfor
  return [0, 0]
endfunc

func s:ScreenAll(buf)
  let height = term_getsize(a:buf)[0]
  return join(map(range(1, height), {_, l -> term_getline(a:buf, l)}), "\n")
endfunc

" Input Mode keeps the visible cursor on the harness cursor while typing.
func Test_avim_session_helper_cursor()
  CheckFeature terminal
  let repo = s:Repo()
  let buf = 0
  try
    let $VIMRUNTIME = fnamemodify($VIMRUNTIME, ':p')
    let buf = term_start([fnamemodify(GetVimProg(), ':p'), '-u', 'NORC', '-N', '-U', 'NONE', '-i', 'NONE',
          \ '--cmd', 'set t_u7=',
          \ '--cmd', 'let g:avim_harness = "printf ''CUR:''; exec cat"'], #{
          \ cwd: repo,
          \ term_rows: 24,
          \ term_cols: 100,
          \ })
    call WaitForAssert({-> assert_match('CUR:', s:Screen(buf))}, 20000)
    call term_sendkeys(buf, 'i')
    call WaitForAssert({-> assert_match('Input Mode', s:Screen(buf))}, 10000)
    call WaitForAssert({-> assert_match('CUR:', s:Screen(buf))}, 10000)
    call term_sendkeys(buf, 'xy')
    call WaitForAssert({-> assert_match('xy', s:Screen(buf))}, 10000)
    let pos = s:Find(buf, 'xy')
    call assert_true(pos[0] > 1 && pos[1] > 1, string(pos))
    call WaitForAssert({-> assert_equal([pos[0], pos[1] + 2], term_getcursor(buf)[0:1])}, 10000)

    " The Built-In Terminal cursor follows typing too.
    call term_sendkeys(buf, "\<C-]>")
    call WaitForAssert({-> assert_match('Standard Mode', s:Screen(buf))}, 10000)
    call term_sendkeys(buf, "\<Tab>")
    call term_sendkeys(buf, 'i')
    call WaitForAssert({-> assert_match('Input Mode', s:Screen(buf))}, 10000)
    call term_sendkeys(buf, 'zz')
    call WaitForAssert({-> assert_match('zz', s:Screen(buf))}, 10000)
    let spos = s:Find(buf, 'zz')
    call assert_true(spos[0] > 1 && spos[1] > 1, string(spos))
    call WaitForAssert({-> assert_equal([spos[0], spos[1] + 2], term_getcursor(buf)[0:1])}, 10000)
  finally
    call s:Stop(buf, repo)
  endtry
endfunc

" Everything that aVim wrote to the terminal, see s:StartHarness().
let s:output = ''

func s:Output(channel, msg)
  let s:output ..= a:msg
endfunc

" When the editor drew something while the user was typing in the Agent, its own
" cursor showed up in the panel, until the compositor was next.  This does not
" show in term_getcursor(), look at what is written.
func Test_avim_session_no_editor_cursor()
  CheckFeature terminal
  let repo = s:Repo()
  let buf = 0
  try
    let buf = s:StartHarness(repo, [
          \ 'printf "one\r\ntwo\r\nREADY\033[?25l"',
          \ 'exec sleep 9999',
          \ ], 'READY', [], #{callback: function('s:Output')})
    call s:EnterInput(buf)
    call s:AssertCursor(buf, 0)
    " Let the editor finish what belongs to the change of the mode.
    call term_wait(buf, 500)
    let s:output = ''
    for name in ['first', 'second', 'third']
      call writefile(['x'], repo .. '/' .. name)
      call WaitForAssert({-> assert_match(name, s:Screen(buf))}, 20000)
    endfor
    call term_wait(buf, 100)
    call assert_notmatch("\<Esc>\\[?[0-9;]*25h", s:output)

    " The editor shows it again when it is for a file or the command line.
    call s:LeaveInput(buf)
    call term_sendkeys(buf, ':')
    call s:AssertCursor(buf, 1)
    call term_sendkeys(buf, "\<Esc>")
  finally
    call s:Stop(buf, repo)
    let s:output = ''
  endtry
endfunc

" A harness that pauses in the middle of a redraw, without a synchronized
" update.  Its cursor was shown where it was drawing.
func Test_avim_session_no_drawing_cursor()
  CheckFeature terminal
  let repo = s:Repo()
  let buf = 0
  try
    let buf = s:StartHarness(repo, [
          \ 'printf "one\r\ntwo\r\nREADY"',
          \ 'read line',
          \ 'i=0',
          \ 'while [ $i -lt 100 ]; do',
          \ '  i=$((i + 1))',
          \ '  printf "\0337\033[2;5Hdraw $i"',
          \ '  sleep 0.004',
          \ '  printf "\0338"',
          \ '  sleep 0.03',
          \ 'done',
          \ 'printf "\033[5;1HDONE"',
          \ 'exec sleep 9999',
          \ ], 'READY', [], #{callback: function('s:Output')})
    call s:EnterInput(buf)
    call s:AssertCursor(buf, 1)
    let row = s:Find(buf, 'one')[0] + 1
    let s:output = ''
    call term_sendkeys(buf, "\<CR>")
    call WaitForAssert({-> assert_match('DONE', s:Screen(buf))}, 20000)
    " Nearly all of them were wrong.  On a busy system "sleep" can take so long
    " that a few still are.
    let shown = split(s:output, "\<Esc>\\[?25h", 1)[:-2]
    call assert_true(len(shown) > 20, 'shown: ' .. len(shown))
    call filter(shown, {_, v -> v =~ "\<Esc>\\[" .. row .. ';\d\+H$'})
    call assert_true(len(shown) < 20, 'shown while drawing: ' .. len(shown))
    " It does go where the harness leaves it.
    let pos = s:Find(buf, 'DONE')
    call WaitForAssert({-> assert_equal([pos[0], pos[1] + 4], term_getcursor(buf)[0:1])}, 10000)
  finally
    call s:Stop(buf, repo)
    let s:output = ''
  endtry
endfunc

" Standard Mode hides the host cursor.  Input Mode, Select Mode, and the
" command line show it again.
func Test_avim_session_standard_cursor()
  CheckFeature terminal
  let repo = s:Repo()
  let buf = 0
  try
    let buf = s:Start(repo)
    call WaitForAssert({-> assert_match('aVim', term_getline(buf, 1))}, 20000)
    " The harness starts in Terminal-Job.  Leave it so the label is Standard.
    call term_sendkeys(buf, "\<C-]>")
    call WaitForAssert({-> assert_match('Standard Mode', s:Screen(buf))}, 10000)
    call WaitForAssert({-> assert_equal(0, term_getcursor(buf)[2].visible)}, 10000)

    call term_sendkeys(buf, 'i')
    call WaitForAssert({-> assert_match('Input Mode', s:Screen(buf))}, 10000)
    call WaitForAssert({-> assert_equal(1, term_getcursor(buf)[2].visible)}, 10000)
    call term_sendkeys(buf, "\<C-]>")
    call WaitForAssert({-> assert_match('Standard Mode', s:Screen(buf))}, 10000)
    call WaitForAssert({-> assert_equal(0, term_getcursor(buf)[2].visible)}, 10000)

    call term_sendkeys(buf, 'v')
    call WaitForAssert({-> assert_match('Select Mode', s:Screen(buf))}, 10000)
    call WaitForAssert({-> assert_equal(1, term_getcursor(buf)[2].visible)}, 10000)
    call term_sendkeys(buf, "\<Esc>")
    call WaitForAssert({-> assert_match('Standard Mode', s:Screen(buf))}, 10000)
    call WaitForAssert({-> assert_equal(0, term_getcursor(buf)[2].visible)}, 10000)

    call term_sendkeys(buf, ':')
    call WaitForAssert({-> assert_equal(1, term_getcursor(buf)[2].visible)}, 10000)
    call term_sendkeys(buf, "\<Esc>")
    call WaitForAssert({-> assert_match('Standard Mode', s:Screen(buf))}, 10000)
    call WaitForAssert({-> assert_equal(0, term_getcursor(buf)[2].visible)}, 10000)
  finally
    call s:Stop(buf, repo)
  endtry
endfunc

func s:AssertCursor(buf, visible)
  call WaitForAssert({-> assert_equal(a:visible, term_getcursor(a:buf)[2].visible)}, 10000)
endfunc

" A file has a cursor in Standard Mode, whatever way it gets in the window.
" The panels, the explorers and the dialogs do not.
func Test_avim_session_file_cursor()
  CheckFeature terminal
  let repo = s:Repo()
  let buf = 0
  try
    call writefile(['one', 'CHANGED'], repo .. '/a.txt')
    let buf = s:Start(repo)
    call WaitForAssert({-> assert_match('a\.txt', s:Screen(buf))}, 20000)
    call term_sendkeys(buf, "\<C-]>")
    call WaitForAssert({-> assert_match('Standard Mode', s:Screen(buf))}, 10000)
    call s:AssertCursor(buf, 0)

    " Browse the changes: the cursor is on the text and follows the keys.
    call term_sendkeys(buf, ' d')
    call s:AssertCursor(buf, 0)
    call term_sendkeys(buf, "gg/a.txt\<CR>\<CR>")
    call WaitForAssert({-> assert_match('CHANGED', s:Screen(buf))}, 10000)
    call s:AssertCursor(buf, 1)
    call term_sendkeys(buf, 'G0')
    call WaitForAssert({-> assert_equal(s:Find(buf, 'CHANGED'), term_getcursor(buf)[0:1])}, 10000)
    call term_sendkeys(buf, 'll')
    let pos = s:Find(buf, 'CHANGED')
    call WaitForAssert({-> assert_equal([pos[0], pos[1] + 2], term_getcursor(buf)[0:1])}, 10000)
    call s:AssertCursor(buf, 1)

    " The other tab is the Agent.
    call term_sendkeys(buf, "\<S-Tab>")
    call WaitForAssert({-> assert_notmatch('CHANGED', s:Screen(buf))}, 10000)
    call s:AssertCursor(buf, 0)
    call term_sendkeys(buf, "\<S-Tab>")
    call WaitForAssert({-> assert_match('CHANGED', s:Screen(buf))}, 10000)
    call s:AssertCursor(buf, 1)

    " Showing another tab from an explorer does not show the cursor there.
    call term_sendkeys(buf, ' f')
    call s:AssertCursor(buf, 0)
    call term_sendkeys(buf, "\<S-Tab>")
    call WaitForAssert({-> assert_notmatch('CHANGED', s:Screen(buf))}, 10000)
    call term_sendkeys(buf, "\<S-Tab>")
    call WaitForAssert({-> assert_match('CHANGED', s:Screen(buf))}, 10000)
    call term_wait(buf, 200)
    call s:AssertCursor(buf, 0)

    " A dialog on top of a file.
    call term_sendkeys(buf, ' m')
    call s:AssertCursor(buf, 1)
    call term_sendkeys(buf, ' o')
    call s:AssertCursor(buf, 0)
    call term_sendkeys(buf, "\<Esc>")
    call s:AssertCursor(buf, 1)

    " Hiding and showing the terminal leaves the cursor on the file.  In the
    " terminal there is none, and hiding it from there goes back to the file.
    let file = s:Find(buf, 'CHANGED')
    call term_sendkeys(buf, ' t')
    call s:AssertCursor(buf, 1)
    call term_sendkeys(buf, ' t')
    call WaitForAssert({-> assert_match('\$', s:Screen(buf))}, 10000)
    call s:AssertCursor(buf, 1)
    call WaitForAssert({-> assert_equal(file[0], term_getcursor(buf)[0])}, 10000)
    call term_sendkeys(buf, "\<Tab>")
    call s:AssertCursor(buf, 0)
    call term_sendkeys(buf, ' t')
    call s:AssertCursor(buf, 1)

    " A new file, and a file without a name.
    call term_sendkeys(buf, "\<S-Tab>")
    call s:AssertCursor(buf, 0)
    call term_sendkeys(buf, ":edit fresh.txt\<CR>")
    call WaitForAssert({-> assert_match('fresh.txt', s:Screen(buf))}, 10000)
    call s:AssertCursor(buf, 1)
    call term_sendkeys(buf, "ihello\<Esc>")
    call WaitForAssert({-> assert_match('hello', s:Screen(buf))}, 10000)
    call WaitForAssert({-> assert_match('Standard Mode', s:Screen(buf))}, 10000)
    call s:AssertCursor(buf, 1)
    call term_sendkeys(buf, ":w\<CR>:enew\<CR>")
    call WaitForAssert({-> assert_match('No Name', s:Screen(buf))}, 10000)
    call s:AssertCursor(buf, 1)
  finally
    call s:Stop(buf, repo)
  endtry
endfunc

" The file was changed by something else since it was read: ":write" asks
" before it overwrites that.  The prompt after it does not leave the cursor
" visible in the panels.
func Test_avim_session_close_unsaved()
  CheckFeature terminal
  let repo = s:Repo()
  let buf = 0
  try
    let buf = s:Start(repo)
    call WaitForAssert({-> assert_match('Standard Mode', s:Screen(buf))}, 20000)
    call term_sendkeys(buf, ":edit a.txt\<CR>")
    call WaitForAssert({-> assert_match('1 one', s:Screen(buf))}, 10000)
    call term_sendkeys(buf, 'Amine')
    call WaitForAssert({-> assert_match('1 onemine', s:Screen(buf))}, 10000)
    call term_sendkeys(buf, "\<Esc>")
    call WaitForAssert({-> assert_match('Standard Mode', s:Screen(buf))}, 10000)
    call writefile(['theirs, and longer'], repo .. '/a.txt')

    for answer in ['n', 'y']
      call term_sendkeys(buf, ' x')
      call WaitForAssert({-> assert_match('Keep them?', s:Screen(buf))}, 10000)
      call s:AssertCursor(buf, 0)
      call term_sendkeys(buf, "\<CR>")
      call WaitForAssert({-> assert_match('want to write to it', s:Screen(buf))}, 10000)
      call assert_equal(['theirs, and longer'], readfile(repo .. '/a.txt'))
      call term_sendkeys(buf, answer)
      call WaitForAssert({-> assert_match('Press ENTER', s:Screen(buf))}, 10000)
      call term_sendkeys(buf, "\<CR>")
      call WaitForAssert({-> assert_notmatch('Press ENTER', s:Screen(buf))}, 10000)
      if answer == 'n'
        call assert_match('1 onemine', s:Screen(buf))
        call assert_equal(['theirs, and longer'], readfile(repo .. '/a.txt'))
        call s:AssertCursor(buf, 1)
      endif
    endfor
    call assert_equal(['onemine'], readfile(repo .. '/a.txt'))
    call WaitForAssert({-> assert_notmatch('onemine', s:Screen(buf))}, 10000)
    call s:AssertCursor(buf, 0)

    " The same prompt after a command in a panel.
    call term_sendkeys(buf, ":echo \"x\\ny\"\<CR>")
    call WaitForAssert({-> assert_match('Press ENTER', s:Screen(buf))}, 10000)
    call term_sendkeys(buf, "\<CR>")
    call s:AssertCursor(buf, 0)
  finally
    call s:Stop(buf, repo)
  endtry
endfunc

" Unfocused panels stay grey.  Input Mode does not put the color back.
func Test_avim_session_unfocused_panels_stay_grey()
  CheckFeature terminal
  let repo = s:Repo()
  let buf = 0
  try
    call writefile(['x'], repo .. '/b.txt')
    call writefile(['y'], repo .. '/c.txt')
    let buf = s:Start(repo)
    call WaitForAssert({-> assert_match('b.txt', s:Screen(buf))}, 20000)
    let pos = s:Find(buf, 'Diff Explorer')
    let file = s:Find(buf, 'b.txt')
    let other = s:Find(buf, 'c.txt')
    call assert_true(pos[0] > 1, string(pos))
    call assert_true(file[0] > 1, string(file))
    call assert_true(other[0] > 1, string(other))
    " Every unfocused cell is the same grey, including after the cursor has
    " been in that panel and left it again.
    call WaitForAssert({-> assert_equal('#6c6c6c', s:Fg(buf, pos))}, 10000)
    call assert_equal('#6c6c6c', s:Fg(buf, file))
    " A filled row that is not the cursor line keeps the scheme background.
    " Greying backgrounds made those rows a different color from the empty ones.
    let backs = [s:Bg(buf, file), s:Bg(buf, other)]
    call assert_true(index(backs, '#16181d') >= 0, string(backs))
    call assert_equal('#16181d', s:Bg(buf, s:Find(buf, '~')))

    " The cursor is in the Main Panel.  Entering Input Mode keeps the Diff
    " Explorer grey.
    call term_sendkeys(buf, 'i')
    call WaitForAssert({-> assert_match('Input Mode', s:Screen(buf))}, 10000)
    call WaitForAssert({-> assert_equal('#6c6c6c', s:Fg(buf, pos))}, 10000)
    call assert_equal('#6c6c6c', s:Fg(buf, file))

    call term_sendkeys(buf, "\<C-]>")
    call WaitForAssert({-> assert_match('Standard Mode', s:Screen(buf))}, 10000)
    " Tab moves Main -> Terminal -> Diff Explorer.  That panel is then colored.
    call term_sendkeys(buf, "\<Tab>\<Tab>")
    call WaitForAssert({-> assert_true(s:Fg(buf, pos) != '#6c6c6c')}, 10000)
    " Back to the Main Panel.  The Diff Explorer is grey again, the whole row.
    call term_sendkeys(buf, "\<Tab>")
    call WaitForAssert({-> assert_equal('#6c6c6c', s:Fg(buf, pos))}, 10000)
    call assert_equal('#6c6c6c', s:Fg(buf, file))
    call assert_equal('#16181d', s:Bg(buf, s:Find(buf, '~')))
  finally
    call s:Stop(buf, repo)
  endtry
endfunc

" Showing and hiding the Built-In Terminal leaves the cursor where it is, also
" with the helper processes.
func Test_avim_session_toggle_keeps_focus()
  CheckFeature terminal
  let repo = s:Repo()
  let buf = 0
  try
    call writefile(['x'], repo .. '/b.txt')
    let buf = s:StartHarness(repo, ['echo AGENT-READY', 'exec cat'], 'AGENT-READY')
    call WaitForAssert({-> assert_match('Standard Mode', s:Screen(buf))}, 10000)
    let n = 0
    for [go, panel] in [[' m', 'main'], [' d', 'diff'], [' f', 'diff'],
          \ [" m:edit b.txt\r", 'main']]
      call term_sendkeys(buf, go)
      sleep 300m
      for i in range(2)
        call term_sendkeys(buf, ' t')
        sleep 700m
        let n += 1
        call term_sendkeys(buf, ":echo 'AT' .. " .. n .. " .. '=' .. w:avim_panel\r")
        call WaitForAssert({-> assert_match('AT' .. n .. '=' .. panel, s:Screen(buf))}, 10000)
      endfor
    endfor

    " Back in the Agent the keys of Input Mode reach it, not the shell.
    call term_sendkeys(buf, "\<S-Tab>")
    sleep 300m
    call term_sendkeys(buf, ' t')
    sleep 700m
    call term_sendkeys(buf, ' t')
    sleep 700m
    call term_sendkeys(buf, 'i')
    call WaitForAssert({-> assert_match('Input Mode', s:Screen(buf))}, 10000)
    call term_sendkeys(buf, "TO-THE-AGENT\r")
    call WaitForAssert({-> assert_match('TO-THE-AGENT', s:Screen(buf))}, 10000)
    " Above the line between the Main Panel and the terminal.
    let typed = s:Find(buf, 'TO-THE-AGENT')[0]
    let ready = s:Find(buf, 'AGENT-READY')[0]
    call assert_inrange(ready + 1, ready + 3, typed)
  finally
    call s:Stop(buf, repo)
  endtry
endfunc

" The rows of the Agent that show "~": it has been scrolled past its last line.
func s:Gap(buf)
  return len(filter(split(s:ScreenAll(a:buf), "\n"), {_, l -> l =~ "\u2502\\~"}))
endfunc

" The Agent in Standard Mode never ends in "~" rows, whatever changed its
" height and wherever its cursor is.
func Test_avim_session_agent_no_gap()
  CheckFeature terminal
  let repo = s:Repo()
  let buf = 0
  try
    call writefile(['x'], repo .. '/b.txt')
    let buf = s:StartHarness(repo, ['seq 1 100', 'echo END-OF-CHAT', 'exec sleep 9999'],
          \ 'END-OF-CHAT')
    let prompt = 'Standard Mode'
    call WaitForAssert({-> assert_match(prompt, s:Screen(buf))}, 10000)
    let results = {}
    for [where, keys] in [['bottom', 'G'], ['middle', 'Gkkkkk'], ['top', 'gg']]
      " Hide the terminal, put the cursor somewhere, show the terminal.
      call term_sendkeys(buf, ' t')
      sleep 700m
      call term_sendkeys(buf, ' m' .. keys)
      sleep 300m
      call term_sendkeys(buf, ' t')
      sleep 700m
      let results[where .. ' shown'] = s:Gap(buf)
      call term_sendkeys(buf, "\<C-\>\<C-N> m")
      sleep 700m
      let results[where .. ' back'] = s:Gap(buf)
    endfor

    " The height changes while a file is shown, then back to the Agent.
    call term_sendkeys(buf, ' tG')
    sleep 700m
    call term_sendkeys(buf, ":edit b.txt\r")
    sleep 300m
    call term_sendkeys(buf, ' t')
    sleep 700m
    call term_sendkeys(buf, "\<C-\>\<C-N> m\<S-Tab>")
    sleep 700m
    let results['other tab'] = s:Gap(buf)

    call assert_equal(filter(copy(results), '0'), filter(results, 'v:val > 0'))
  finally
    call s:Stop(buf, repo)
  endtry
endfunc

" A dialog over a panel without the cursor has its color all the way around:
" the border and the padding are part of it, not of that panel.
func Test_avim_session_dialog_border_not_grey()
  CheckFeature terminal
  let repo = s:Repo()
  let buf = 0
  try
    call writefile(['x'], repo .. '/b.txt')
    let buf = s:Start(repo)
    call WaitForAssert({-> assert_match('b.txt', s:Screen(buf))}, 20000)
    call term_sendkeys(buf, "\<C-\>\<C-N>")
    call WaitForAssert({-> assert_match('Standard Mode', s:Screen(buf))}, 10000)
    call term_sendkeys(buf, ' f')
    call WaitForAssert({-> assert_match('File Explorer', s:Screen(buf))}, 10000)
    " Below the title is the only file.
    call term_sendkeys(buf, "jj \<Del>")
    call WaitForAssert({-> assert_match('about to be deleted', s:Screen(buf))}, 10000)

    " The dialog is over the Main Panel, which does not have the cursor.  Its
    " last corner is drawn last.
    call WaitForAssert({-> assert_match("\u256f", s:Screen(buf))}, 10000)
    let [top, left] = s:Find(buf, "\u256d")
    let right = s:Find(buf, "\u256e")[1]
    let bottom = s:Find(buf, "\u2570")[0]
    call assert_true(top > 0 && bottom > top && right > left)
    let cells = map(range(left, right), {_, c -> [top, c]})
          \ + map(range(left, right), {_, c -> [bottom, c]})
          \ + map(range(top, bottom), {_, r -> [r, left]})
          \ + map(range(top, bottom), {_, r -> [r, right]})
    let color = s:Fg(buf, [top, left])
    call assert_notequal('#6c6c6c', color)
    call WaitForAssert({-> assert_equal([], filter(copy(cells),
          \ {_, pos -> s:Fg(buf, pos) != color}))}, 10000)
    call term_sendkeys(buf, "\<Esc>")
  finally
    call s:Stop(buf, repo)
  endtry
endfunc

" Characters that Vim displays as <xx> or takes for wide emojis have the width
" of a terminal in a panel.  The agent only redraws cells that it changes, one
" cell off leaves letters behind.
func Test_avim_session_character_widths()
  CheckFeature termguicolors
  let repo = s:Repo()
  let buf = 0
  " The terminal of the test has to use one cell as well.
  set noemoji
  try
    call writefile(split(join([
          \ "\e[2;1H> Try «edit» · é here to... to create",
          \ "\e[3;1HA · Max · Claude",
          \ "\e[4;1H\u23fa Reply \u23f8 paused",
          \ "\e[5;1H\U0001f468\u200d\U0001f469 | a\u200bb |",
          \ "\e[6;1H日本|日本|",
          \ "\e[7;1HREADY"], ''), "\n", 1), repo .. '/one.txt', 'b')
    " Only the cells that differ, and in row 6 one half of a wide character.
    call writefile([join([
          \ "\e[2;3Hcan you please\e[0m\e[2;17H\e[K",
          \ "\e[4;1H \e[4;9H \e[4;11HPAUSED",
          \ "\e[6;2Hx\e[6;8Hy",
          \ "\e[7;1HDONE "], '')], repo .. '/two.txt', 'b')
    let buf = s:StartHarness(repo, ['stty raw -echo', 'cat one.txt',
          \ 'while ! test -f go; do sleep .05; done', 'cat two.txt',
          \ 'exec sleep 9999'], 'READY')
    let top = s:Find(buf, 'READY')
    let Row = {n -> substitute(strcharpart(term_getline(buf, top[0] - 7 + n),
          \ top[1] - 1), '\s*$', '', '')}
    for mode in ['standard', 'input']
      if mode == 'input'
        call s:EnterInput(buf)
      endif
      call WaitForAssert({-> assert_equal('A · Max · Claude', Row(3))}, 10000)
      call assert_equal('> Try «edit» · é here to... to create', Row(2), mode)
      " What Vim draws after a wide emoji is in the same column.
      call assert_equal("\u23fa Reply \u23f8 paused", Row(4), mode)
      call assert_equal('日本|日本|', Row(6), mode)
      let col = strdisplaywidth(matchstr(Row(5), '.*|\ze a'))
      call assert_equal(6, col, mode .. ': ' .. Row(5))
    endfor
    call writefile([], repo .. '/go')
    for mode in ['input', 'standard']
      if mode == 'standard'
        call s:LeaveInput(buf)
      endif
      call WaitForAssert({-> assert_equal('DONE', Row(7))}, 10000)
      call assert_equal('> can you please', Row(2), mode)
      call assert_equal('  Reply   PAUSED', Row(4), mode)
      call assert_equal(' x本|日y |', Row(6), mode)
    endfor
  finally
    call s:Stop(buf, repo)
    set emoji&
  endtry
endfunc

" The edge of a colored area that is made of half blocks does not stand out in
" a panel without the cursor.  Hidden text does not become visible.
func Test_avim_session_unfocused_blocks()
  CheckFeature termguicolors
  let repo = s:Repo()
  let buf = 0
  try
    let buf = s:StartHarness(repo, [
          \ 'printf "\033[38;2;20;27;34m▄▄EDGE\033[0m\r\n"',
          \ 'printf "\033[38;2;250;250;250m▀▀TOP\033[0m\r\n"',
          \ 'printf "\033[38;2;20;27;34;48;2;20;27;34mHIDDEN\033[0m\r\n"',
          \ 'echo READY', 'exec sleep 9999'], 'READY')
    let edge = s:Find(buf, '▄▄EDGE')
    let bright = s:Find(buf, '▀▀TOP')
    let hidden = s:Find(buf, 'HIDDEN')
    " The colors of the program with the cursor in the panel.
    call WaitForAssert({-> assert_equal('#141b22', s:Fg(buf, edge))}, 10000)
    call assert_equal('#fafafa', s:Fg(buf, bright))
    " Standard Mode without the cursor, painted by the compositor.
    call term_sendkeys(buf, "\<Tab>")
    call WaitForAssert({-> assert_equal('#6c6c6c', s:WordFg(buf, 'READY'))},
          \ 10000)
    call WaitForAssert({-> assert_equal('#141b22', s:Fg(buf, edge))}, 10000)
    call assert_equal('#6c6c6c', s:WordFg(buf, 'EDGE'))
    call assert_equal('#6c6c6c', s:Fg(buf, bright))
    call assert_equal('#141b22', s:Fg(buf, hidden))
  finally
    call s:Stop(buf, repo)
  endtry
endfunc

" Ghostty encodes CTRL-] as a kitty sequence.  That still leaves Input Mode.
func Test_avim_session_kitty_ctrl_bracket_leaves_input()
  CheckFeature terminal
  let repo = s:Repo()
  let buf = 0
  try
    let buf = s:Start(repo)
    call WaitForAssert({-> assert_match('aVim', term_getline(buf, 1))}, 20000)
    call term_sendkeys(buf, 'i')
    call WaitForAssert({-> assert_match('Input Mode', s:Screen(buf))}, 10000)
    call term_sendkeys(buf, "\<Esc>[93;5u")
    call WaitForAssert({-> assert_match('Standard Mode', s:Screen(buf))}, 10000)
    call term_sendkeys(buf, 'i')
    call WaitForAssert({-> assert_match('Input Mode', s:Screen(buf))}, 10000)
    call term_sendkeys(buf, "\<Esc>[27;5;29~")
    call WaitForAssert({-> assert_match('Standard Mode', s:Screen(buf))}, 10000)
  finally
    call s:Stop(buf, repo)
  endtry
endfunc

func s:Fg(buf, pos)
  return tolower(term_scrape(a:buf, a:pos[0])[a:pos[1] - 1].fg)
endfunc

func s:Bg(buf, pos)
  return tolower(term_scrape(a:buf, a:pos[0])[a:pos[1] - 1].bg)
endfunc

func s:IsGrey(fg)
  if a:fg !~# '^#\x\{6\}$'
    return 0
  endif
  let r = str2nr(a:fg[1:2], 16)
  let g = str2nr(a:fg[3:4], 16)
  let b = str2nr(a:fg[5:6], 16)
  return abs(r - g) <= 2 && abs(g - b) <= 2 && abs(r - b) <= 2
endfunc

" Input Mode mouse events over the Agent hole reach the helper in panel cells.
func Test_avim_session_helper_mouse()
  CheckFeature terminal
  CheckFeature mouse
  let repo = s:Repo()
  let buf = 0
  try
    let $VIMRUNTIME = fnamemodify($VIMRUNTIME, ':p')
    let buf = term_start([fnamemodify(GetVimProg(), ':p'), '-u', 'NORC', '-N', '-U', 'NONE', '-i', 'NONE',
          \ '--cmd', 'set t_u7= mouse=a',
          \ '--cmd', 'let g:avim_harness = "printf ''\\033[?1000h\\033[?1006hMOUSE-READY\\n''; stty raw -echo; exec cat -v"'], #{
          \ cwd: repo,
          \ term_rows: 24,
          \ term_cols: 100,
          \ })
    call WaitForAssert({-> assert_match('aVim', term_getline(buf, 1))}, 20000)
    call WaitForAssert({-> assert_match('MOUSE-READY', s:Screen(buf))}, 20000)
    call term_sendkeys(buf, 'i')
    call WaitForAssert({-> assert_match('Input Mode', s:Screen(buf))}, 10000)
    call WaitForAssert({-> assert_match('MOUSE-READY', s:Screen(buf))}, 10000)
    let pos = s:Find(buf, 'MOUSE-READY')
    call assert_true(pos[0] > 1 && pos[1] > 1, string(pos))
    " Click the first cell of the helper text.  The helper must see panel
    " coordinates, not the screen cell under the pointer.
    call term_sendkeys(buf, printf("\<Esc>[<0;%d;%dM", pos[1], pos[0]))
    call WaitForAssert({-> assert_match('\^\[\[<0;1;1M', s:Screen(buf))}, 10000)
    call term_sendkeys(buf, printf("\<Esc>[<65;%d;%dM", pos[1], pos[0]))
    call WaitForAssert({-> assert_match('\^\[\[<65;1;1M', s:Screen(buf))}, 10000)
    call term_sendkeys(buf, "\<C-]>")
    call WaitForAssert({-> assert_match('Standard Mode', s:Screen(buf))}, 10000)
    call term_sendkeys(buf, printf("\<Esc>[<65;%d;%dM", pos[1], pos[0]))
    call WaitForAssert({-> assert_match('Cannot scroll the chat in Standard', s:Screen(buf))}, 10000)
  finally
    call s:Stop(buf, repo)
  endtry
endfunc

" Input Mode mouse events over the Built-In Terminal hole reach the shell helper.
func Test_avim_session_shell_mouse()
  CheckFeature terminal
  CheckFeature mouse
  let repo = s:Repo()
  let buf = 0
  try
    let $VIMRUNTIME = fnamemodify($VIMRUNTIME, ':p')
    let buf = term_start([fnamemodify(GetVimProg(), ':p'), '-u', 'NORC', '-N', '-U', 'NONE', '-i', 'NONE',
          \ '--cmd', 'set t_u7= mouse=a',
          \ '--cmd', 'let g:avim_harness = "echo HELPER-PROBE; exec sleep 9999"'], #{
          \ cwd: repo,
          \ term_rows: 24,
          \ term_cols: 100,
          \ })
    call WaitForAssert({-> assert_match('aVim', term_getline(buf, 1))}, 20000)
    call WaitForAssert({-> assert_match('HELPER-PROBE', s:Screen(buf))}, 20000)
    call term_sendkeys(buf, "\<Tab>")
    call WaitForAssert({-> assert_match('Standard Mode', s:Screen(buf))}, 10000)
    call term_sendkeys(buf, 'i')
    call WaitForAssert({-> assert_match('Input Mode', s:Screen(buf))}, 10000)
    call term_sendkeys(buf, "printf '\\033[?1000h\\033[?1006hSHELL-MOUSE\\n'; cat -v\<CR>")
    call WaitForAssert({-> assert_match('SHELL-MOUSE', s:Screen(buf))}, 10000)
    let pos = s:Find(buf, 'SHELL-MOUSE')
    call assert_true(pos[0] > 1 && pos[1] > 1, string(pos))
    call term_sendkeys(buf, printf("\<Esc>[<0;%d;%dM", pos[1], pos[0]))
    " The shell hole is not at the top-left of the screen, so a translated
    " click lands on a smaller panel cell than the screen cell.
    call WaitForAssert({-> assert_match('\^\[\[<0;\d\+;\d\+M', s:Screen(buf))}, 10000)
    let got = matchlist(s:Screen(buf), '\^\[\[<0;\(\d\+\);\(\d\+\)M')
    call assert_true(len(got) >= 3, string(got))
    call assert_true(str2nr(got[1]) < pos[1] || str2nr(got[2]) < pos[0], string(got))
  finally
    call s:Stop(buf, repo)
  endtry
endfunc

" A window resize reaches the Agent helper pty.
func Test_avim_session_helper_resize()
  CheckFeature terminal
  let repo = s:Repo()
  let buf = 0
  try
    let $VIMRUNTIME = fnamemodify($VIMRUNTIME, ':p')
    let buf = term_start([fnamemodify(GetVimProg(), ':p'), '-u', 'NORC', '-N', '-U', 'NONE', '-i', 'NONE',
          \ '--cmd', 'set t_u7=',
          \ '--cmd', 'let g:avim_harness = "echo SIZE $(stty size); old=$(stty size); while [ \"$(stty size)\" = \"$old\" ]; do sleep 0.1; done; echo SIZE $(stty size); exec sleep 9999"'], #{
          \ cwd: repo,
          \ term_rows: 24,
          \ term_cols: 100,
          \ })
    call WaitForAssert({-> assert_match('aVim', term_getline(buf, 1))}, 20000)
    call WaitForAssert({-> assert_match('SIZE ', s:Screen(buf))}, 20000)
    let before = matchstr(s:Screen(buf), 'SIZE \d\+ \d\+')
    call assert_match('SIZE \d\+ \d\+', before)
    call term_setsize(buf, 30, 120)
    call WaitForAssert({-> assert_match('Diff Explorer', s:ScreenAll(buf))}, 10000)
    call WaitForAssert({-> assert_true(matchstr(s:ScreenAll(buf), 'SIZE \d\+ \d\+', 0, 2) != ''
          \ && matchstr(s:ScreenAll(buf), 'SIZE \d\+ \d\+', 0, 2) != before)}, 10000)
  finally
    call s:Stop(buf, repo)
  endtry
endfunc

" Helper cells keep 24-bit color through the compositor overlay.
func Test_avim_session_helper_truecolor()
  CheckFeature terminal
  let repo = s:Repo()
  let buf = 0
  try
    let $VIMRUNTIME = fnamemodify($VIMRUNTIME, ':p')
    let buf = term_start([fnamemodify(GetVimProg(), ':p'), '-u', 'NORC', '-N', '-U', 'NONE', '-i', 'NONE',
          \ '--cmd', 'set t_u7=',
          \ '--cmd', 'let g:avim_harness = "printf ''\\033[38;2;255;0;128mTRUECOLOR-OK\\033[0m\\n''; exec sleep 9999"'], #{
          \ cwd: repo,
          \ term_rows: 24,
          \ term_cols: 100,
          \ })
    call WaitForAssert({-> assert_match('aVim', term_getline(buf, 1))}, 20000)
    call WaitForAssert({-> assert_match('TRUECOLOR-OK', s:Screen(buf))}, 20000)
    call term_sendkeys(buf, 'i')
    call WaitForAssert({-> assert_match('Input Mode', s:Screen(buf))}, 10000)
    call WaitForAssert({-> assert_match('TRUECOLOR-OK', s:Screen(buf))}, 10000)
    let pos = s:Find(buf, 'TRUECOLOR-OK')
    call assert_true(pos[0] > 0, string(pos))
    call WaitForAssert({-> assert_equal('#ff0080', term_scrape(buf, pos[0])[pos[1] - 1].fg)}, 10000)
  finally
    call s:Stop(buf, repo)
  endtry
endfunc

" A flooding harness must not paint two frames on the Agent panel at once.
func Test_avim_session_helper_frame()
  CheckFeature terminal
  let repo = s:Repo()
  let buf = 0
  try
    let $VIMRUNTIME = fnamemodify($VIMRUNTIME, ':p')
    let buf = term_start([fnamemodify(GetVimProg(), ':p'), '-u', 'NORC', '-N', '-U', 'NONE', '-i', 'NONE',
          \ '--cmd', 'set t_u7=',
          \ '--cmd', 'let g:avim_harness = "n=0; while :; do n=$((n+1)); printf ''\\033[H\\033[J''; r=1; while [ $r -le 16 ]; do printf ''FRAME %06d\\n'' $n; r=$((r+1)); done; sleep 0.01; done"'], #{
          \ cwd: repo,
          \ term_rows: 24,
          \ term_cols: 100,
          \ })
    call WaitForAssert({-> assert_match('aVim', term_getline(buf, 1))}, 20000)
    call WaitForAssert({-> assert_match('FRAME ', s:Screen(buf))}, 20000)
    call term_sendkeys(buf, 'i')
    call WaitForAssert({-> assert_match('Input Mode', s:Screen(buf))}, 10000)
    call WaitForAssert({-> assert_match('FRAME ', s:Screen(buf))}, 10000)
    " Sample while the harness is painting.  A held frame must never show two
    " frame numbers at once.
    let seen = {}
    let mixed = 0
    let deadline = reltime()
    while reltimefloat(reltime(deadline)) < 1.0
      let frames = s:Frames(buf)
      if len(frames) > 1
        let mixed += 1
      endif
      for frame in frames
        let seen[frame] = 1
      endfor
      sleep 1m
    endwhile
    call assert_equal(0, mixed, string(s:Screen(buf)))
    call assert_true(len(keys(seen)) > 1, string(keys(seen)))
    unlet seen
    " File and explorer keys stay usable while the harness keeps painting.
    call term_sendkeys(buf, "\<C-]>")
    call WaitForAssert({-> assert_match('Standard Mode', s:Screen(buf))}, 10000)
    call term_sendkeys(buf, "\<Tab>")
    call WaitForAssert({-> assert_match('Standard Mode', s:Screen(buf))}, 10000)
    call term_sendkeys(buf, " f")
    call WaitForAssert({-> assert_match('File Explorer', s:Screen(buf))}, 10000)
  finally
    call s:Stop(buf, repo)
  endtry
endfunc

" An unfocused Built-In Terminal overlay must not mix two shell frames.
func Test_avim_session_shell_frame()
  CheckFeature terminal
  let repo = s:Repo()
  let buf = 0
  try
    let $VIMRUNTIME = fnamemodify($VIMRUNTIME, ':p')
    let buf = term_start([fnamemodify(GetVimProg(), ':p'), '-u', 'NORC', '-N', '-U', 'NONE', '-i', 'NONE',
          \ '--cmd', 'set t_u7=',
          \ '--cmd', 'let g:avim_harness = "echo HELPER-PROBE; exec sleep 9999"'], #{
          \ cwd: repo,
          \ term_rows: 24,
          \ term_cols: 100,
          \ })
    call WaitForAssert({-> assert_match('aVim', term_getline(buf, 1))}, 20000)
    call WaitForAssert({-> assert_match('HELPER-PROBE', s:Screen(buf))}, 20000)
    call term_sendkeys(buf, "\<Tab>")
    call WaitForAssert({-> assert_match('Standard Mode', s:Screen(buf))}, 10000)
    call term_sendkeys(buf, 'i')
    call WaitForAssert({-> assert_match('Input Mode', s:Screen(buf))}, 10000)
    call term_sendkeys(buf, "n=0; while :; do n=$((n+1)); printf '\\033[H\\033[J'; r=1; while [ $r -le 4 ]; do printf 'FRAME %06d\\n' $n; r=$((r+1)); done; sleep 0.05; done\<CR>")
    call WaitForAssert({-> assert_match('FRAME ', s:Screen(buf))}, 10000)
    call term_sendkeys(buf, "\<C-]>")
    call WaitForAssert({-> assert_match('Standard Mode', s:Screen(buf))}, 10000)
    " Leaving the terminal keeps the shell overlay painting.
    call term_sendkeys(buf, "\<Tab>")
    call WaitForAssert({-> assert_match('FRAME ', s:Screen(buf))}, 10000)
    let seen = {}
    let mixed = 0
    let deadline = reltime()
    while reltimefloat(reltime(deadline)) < 1.0
      let frames = s:Frames(buf)
      if len(frames) > 1
        let mixed += 1
      endif
      for frame in frames
        let seen[frame] = 1
      endfor
      sleep 1m
    endwhile
    call assert_equal(0, mixed, string(s:Screen(buf)))
    call assert_true(len(keys(seen)) > 1, string(keys(seen)))
    unlet seen
  finally
    call s:Stop(buf, repo)
  endtry
endfunc

" Start aVim with a harness that runs the lines of "script" with "sh", and wait
" for "ready" to show up.  "extra" is more arguments, "options" is more for
" term_start().
func s:StartHarness(repo, script, ready, extra = [], options = {})
  let $VIMRUNTIME = fnamemodify($VIMRUNTIME, ':p')
  let dir = a:repo .. '/.git/harness'
  call mkdir(dir, 'p')
  call writefile(a:script, dir .. '/agent.sh')
  let buf = term_start([fnamemodify(GetVimProg(), ':p'), '-u', 'NORC', '-N', '-U', 'NONE', '-i', 'NONE',
        \ '--cmd', 'set t_u7= termguicolors mouse=a',
        \ '--cmd', 'let g:avim_harness = "sh .git/harness/agent.sh"'] + a:extra, extend(#{
        \ cwd: a:repo,
        \ term_rows: 24,
        \ term_cols: 100,
        \ }, a:options))
  call WaitForAssert({-> assert_match(a:ready, s:Screen(buf))}, 20000)
  return buf
endfunc

func s:EnterInput(buf)
  call term_sendkeys(a:buf, 'i')
  call WaitForAssert({-> assert_match('Input Mode', s:Screen(a:buf))}, 10000)
endfunc

func s:LeaveInput(buf)
  call term_sendkeys(a:buf, "\<C-]>")
  call WaitForAssert({-> assert_match('Standard Mode', s:Screen(a:buf))}, 10000)
endfunc

" The cell at the start of "word": its attributes by name.
func s:WordAttr(buf, word, what)
  let pos = s:Find(a:buf, a:word)
  return pos[0] < 1 ? -1 : term_getattr(term_scrape(a:buf, pos[0])[pos[1] - 1].attr, a:what)
endfunc

" Wide and combining characters take the cells they take in any terminal.  The
" border on the right used to move, and the rows of the Diff Explorer were
" damaged.
func Test_avim_session_helper_wide_chars()
  let repo = s:Repo()
  let buf = 0
  try
    let wide = "| \u2705 ok \u65e5\u672c\u8a9e \U1F916 |WIDE"
    let comb = "| cafe\u0301 e\u0301\u0302 |COMB"
    let buf = s:StartHarness(repo, [
          \ 'printf ''\033[2J\033[H''',
          \ 'cat <<END', wide, comb, 'END',
          \ 'printf ''\033[9mSTRIKE\033[0m \033[2mFAINT\033[0m PLAIN\n''',
          \ 'exec sleep 9999'], 'PLAIN')
    for mode in ['standard', 'input']
      if mode == 'input'
        call s:EnterInput(buf)
      endif
      call WaitForAssert({-> assert_equal(1, s:WordAttr(buf, 'STRIKE', 'strike'))}, 5000)
      let top = s:Find(buf, 'WIDE')
      let left = s:Find(buf, 'STRIKE')[1]
      " 1 + 1 + 2 + 4 + 6 + 1 + 2 + 2 cells
      call assert_equal(left + 19, top[1], mode)
      call assert_equal([top[0] + 1, left + 10], s:Find(buf, 'COMB'), mode)
      let line = join(map(term_scrape(buf, top[0]), 'v:val.chars'), '')
      call assert_match("\u2705 ok \u65e5\u672c\u8a9e \U1F916 |WIDE", line, mode)
      call assert_match("cafe\u0301 e\u0301\u0302 |COMB", term_getline(buf, top[0] + 1), mode)
      call assert_notequal(s:WordFg(buf, 'PLAIN'), s:WordFg(buf, 'FAINT'), mode)
    endfor
  finally
    call s:Stop(buf, repo)
  endtry
endfunc

" A harness that is always inside a synchronized update still updates, and one
" that never ends an update does not freeze the panel.
func Test_avim_session_helper_sync_output()
  let repo = s:Repo()
  let buf = 0
  try
    let buf = s:StartHarness(repo, [
          \ 'printf ''\033[2J\033[H\033[?2026hREADY''',
          \ 'i=0; while [ $i -lt 40 ]; do i=$((i+1)); printf ''\033[HFRAME%d.\033[?2026l\033[?2026h'' $i; sleep 0.02; done',
          \ 'printf ''\033[HTHE-END\n''',
          \ 'exec sleep 9999'], 'FRAME\d\+\.')
    call WaitForAssert({-> assert_match('THE-END', s:Screen(buf))}, 5000)
  finally
    call s:Stop(buf, repo)
  endtry
endfunc

" Only a new size is a reason for the harness to draw again.
func Test_avim_session_helper_no_needless_resize()
  let repo = s:Repo()
  let buf = 0
  try
    let buf = s:StartHarness(repo, [
          \ 'n=0; trap ''n=$((n+1)); echo RESIZED$n'' WINCH; echo READY',
          \ 'while :; do sleep 0.05; done'], 'READY')
    call s:EnterInput(buf)
    call s:LeaveInput(buf)
    call term_sendkeys(buf, "\<Tab>\<Tab>\<Tab>")
    call s:EnterInput(buf)
    call s:LeaveInput(buf)
    sleep 200m
    call assert_notmatch('RESIZED', s:Screen(buf))
    call term_sendkeys(buf, ' t')
    call WaitForAssert({-> assert_match('RESIZED1', s:Screen(buf))}, 5000)
    sleep 200m
    call assert_notmatch('RESIZED2', s:Screen(buf))
  finally
    call s:Stop(buf, repo)
  endtry
endfunc

" Keys typed right after the "i" go to the harness in the order they were
" typed, and CTRL-] among them leaves Input Mode.
func Test_avim_session_helper_typed_ahead()
  let repo = s:Repo()
  let buf = 0
  try
    let buf = s:StartHarness(repo, ['stty raw -echo; printf ''READY:''; exec cat -v'], 'READY:')
    for i in range(1, 5)
      call term_sendkeys(buf, "i\<C-]>")
      call term_sendkeys(buf, printf("iab%d\<Up>cd\<C-]>", i))
    endfor
    let want = join(map(range(1, 5), {_, i -> 'ab' .. i .. '^[[Acd'}), '')
    call WaitForAssert({-> assert_match('READY:' .. escape(want, '[]^'), s:Screen(buf))}, 5000)
    call WaitForAssert({-> assert_match('Standard Mode', s:Screen(buf))}, 5000)
  finally
    call s:Stop(buf, repo)
  endtry
endfunc

" CTRL-\ CTRL-N and g:avim_leave_key leave Input Mode as well.  CTRL-\ before
" another key goes to the harness.  The key of the Commit Dialog opens it.
func Test_avim_session_helper_leave_keys()
  let repo = s:Repo()
  let buf = 0
  try
    let buf = s:StartHarness(repo, ['stty raw -echo; printf ''READY:''; exec cat -v'], 'READY:',
          \ ['--cmd', "let g:avim_leave_key = ['<F9>', '<C-g>', '<C-Space>']"])
    for key in ["\<C-\>\<C-N>", "\<Esc>[92;5u\<Esc>[110;5u", "\<Esc>[20~", "\<C-g>",
          \ "\<Esc>[103;5u", "\<Esc>[32;5u", "\<Esc>[27;2u"]
      call s:EnterInput(buf)
      call term_sendkeys(buf, key)
      call WaitForAssert({-> assert_match('Standard Mode', s:Screen(buf), key)}, 5000)
    endfor
    call s:EnterInput(buf)
    call term_sendkeys(buf, "\<C-\>x\<C-N>")
    call WaitForAssert({-> assert_match('READY:^\\x^N', s:Screen(buf))}, 5000)
    call assert_match('Input Mode', s:Screen(buf))
    call term_sendkeys(buf, "\<Esc>[99;6u")
    call WaitForAssert({-> assert_match('nothing to commit', s:Screen(buf))}, 5000)
    call WaitForAssert({-> assert_match('Standard Mode', s:Screen(buf))}, 5000)
    call assert_match('READY:^\\x^N\_s', s:Screen(buf))
  finally
    call s:Stop(buf, repo)
  endtry
endfunc

" The terminal reports keys the way the editor asked for.  A harness that did
" not ask for the same gets what a plain terminal sends.
func Test_avim_session_helper_key_encoding()
  let repo = s:Repo()
  let buf = 0
  try
    let buf = s:StartHarness(repo, ['stty raw -echo; printf ''READY:''; exec cat -v'], 'READY:')
    call s:EnterInput(buf)
    " CTRL-C twice, Shift-Enter, a paste, focus lost, an answer of the terminal,
    " the mouse
    call term_sendkeys(buf, "\<Esc>[27;5;99~\<Esc>[99;5u\<Esc>[13;2u\<Esc>[200~pasted\<Esc>[201~"
          \ .. "\<Esc>[O\<Esc>[?1;2c\<Esc>[<0;40;5M\<Esc>[<0;40;5mend")
    call WaitForAssert({-> assert_match('READY:^C^C^\[^Mpastedend ', s:Screen(buf))}, 5000)
    call s:Stop(buf, repo)

    let repo = s:Repo()
    let buf = s:StartHarness(repo, [
          \ 'stty raw -echo; printf ''\033[>4;2m\033[?2004h\033[?1004hREADY:''; exec cat -v'], 'READY:')
    call s:EnterInput(buf)
    call term_sendkeys(buf, "\<Esc>[13;2u\<Esc>[200~pasted\<Esc>[201~\<Esc>[Oend")
    call WaitForAssert({-> assert_match('READY:^\[\[27;2;13\~^\[\[200\~pasted^\[\[201\~^\[\[Oend ', s:Screen(buf))}, 5000)
  finally
    call s:Stop(buf, repo)
  endtry
endfunc

" The comments on lines of files are put in the prompt of the harness, which then
" has the keys.
func Test_avim_session_helper_comments()
  let repo = s:Repo()
  call writefile(['one', "t\<Esc>wo"], repo .. '/a.txt')
  call writefile(['bee'], repo .. '/b.txt')
  let buf = 0
  try
    let buf = s:StartHarness(repo, [
          \ 'stty raw -echo; printf ''\033[?2004hREADY:''; exec cat -v'], '2 t^\[wo',
          \ ['a.txt', 'b.txt'])
    call term_sendkeys(buf, 'G r')
    call WaitForAssert({-> assert_match('Comment on a.txt:2', s:Screen(buf))}, 10000)
    " a paste in the dialog
    call term_sendkeys(buf, "\<Esc>[200~first\rnext\<Esc>[201~\t\r")
    call WaitForAssert({-> assert_notmatch('Comment on', s:Screen(buf))}, 10000)
    call term_sendkeys(buf, "\<Esc>[Z")
    call term_sendkeys(buf, ' r')
    call WaitForAssert({-> assert_match('Comment on b.txt:1', s:Screen(buf))}, 10000)
    call assert_match('1 more comment in 1 file', s:Screen(buf))
    call term_sendkeys(buf, "second\t\t\r")
    call WaitForAssert({-> assert_match('Input Mode', s:Screen(buf))}, 10000)
    " what is typed now comes after them
    call term_sendkeys(buf, 'end')
    " the lines are wrapped anywhere, compare without the white space
    call WaitForAssert({-> assert_match('READY:^\[\[200\~Pleaseaddressthesereviewcomments:'
          \ .. 'a.txt:2>twofirstnextb.txt:1>beesecond^\[\[201\~end',
          \ substitute(s:MainText(buf), '\_s', '', 'g'))}, 10000)
    " they are not sent again
    call s:LeaveInput(buf)
    call term_sendkeys(buf, "\<Esc>[Z r")
    call WaitForAssert({-> assert_match('Comment on a.txt:2', s:Screen(buf))}, 10000)
    call assert_notmatch('more comment\|Clear comment\|first', s:Screen(buf))
  finally
    call s:Stop(buf, repo)
  endtry
endfunc

" The rows of the Main Panel, without the ones of the left panel.
func s:MainText(buf)
  return join(map(range(3, 24), {_, l -> matchstr(term_getline(a:buf, l), '[|\u2502]\zs.*')}), "\n")
endfunc

" A harness that does not use the mouse is scrolled back with the wheel.  Typing
" goes to the end again.
func Test_avim_session_helper_scrollback()
  let repo = s:Repo()
  let buf = 0
  try
    let buf = s:StartHarness(repo, [
          \ 'i=0; while [ $i -lt 100 ]; do i=$((i+1)); echo LINE$i.; done; exec cat'], 'LINE100\.')
    call s:EnterInput(buf)
    let pos = s:Find(buf, 'LINE100.')
    let up = printf("\<Esc>[<64;%d;%dM", pos[1], pos[0])
    let down = printf("\<Esc>[<65;%d;%dM", pos[1], pos[0])
    call term_sendkeys(buf, repeat(up, 10))
    call WaitForAssert({-> assert_match('LINE60\.', s:Screen(buf))}, 5000)
    call assert_notmatch('LINE100\.', s:Screen(buf))
    call term_sendkeys(buf, repeat(up, 50))
    call WaitForAssert({-> assert_match('LINE1\.', s:Screen(buf))}, 5000)
    call term_sendkeys(buf, down)
    call WaitForAssert({-> assert_notmatch('LINE3\.', s:Screen(buf))}, 5000)
    call assert_match('LINE4\.', s:Screen(buf))
    call term_sendkeys(buf, 'typed')
    call WaitForAssert({-> assert_match('LINE100\.', s:Screen(buf))}, 5000)
    call assert_match('typed', s:Screen(buf))
    " Shift-PageUp.  In Standard Mode the same lines are there, to select and
    " yank them, and the end comes back when the cursor leaves the panel.
    call term_sendkeys(buf, "\<Esc>[5;2~")
    call WaitForAssert({-> assert_notmatch('LINE100\.', s:Screen(buf))}, 5000)
    call s:LeaveInput(buf)
    sleep 100m
    call assert_match('LINE80\.', s:Screen(buf))
    call assert_notmatch('LINE100\.', s:Screen(buf))
    call term_sendkeys(buf, "\<Tab>")
    call WaitForAssert({-> assert_match('LINE100\.', s:Screen(buf))}, 5000)
  finally
    call s:Stop(buf, repo)
  endtry
endfunc

" Lines that scroll off the screen inside a synchronized update are the ones
" that were written, not what was on the screen before the update.
func Test_avim_session_helper_sync_scrollback()
  let repo = s:Repo()
  let buf = 0
  try
    let buf = s:StartHarness(repo, [
          \ 'printf ''OLD\nOLD\nOLD\nOLD\nOLD\nOLD\n\033[?2026h\033[2J\033[3J\033[H''',
          \ 'i=0; while [ $i -lt 60 ]; do i=$((i+1)); echo LINE$i.; done',
          \ 'printf ''\033[?2026l''; exec cat'], 'LINE60\.')
    call s:EnterInput(buf)
    let pos = s:Find(buf, 'LINE60.')
    for i in range(4)
      call term_sendkeys(buf, repeat(printf("\<Esc>[<64;%d;%dM", pos[1], pos[0]), 4))
      let top = [40, 28, 16, 4][i]
      call WaitForAssert({-> assert_match('LINE' .. (top - 1) .. '\.', s:Screen(buf))}, 5000)
      call assert_match('LINE' .. top .. '\.', s:Screen(buf))
      call assert_notmatch('OLD', s:Screen(buf))
    endfor
  finally
    call s:Stop(buf, repo)
  endtry
endfunc

" What the harness wrote last is not lost when it ends.
func Test_avim_session_helper_last_output()
  for i in range(5)
    let repo = s:Repo()
    let buf = 0
    try
      let buf = s:StartHarness(repo, ['sleep 0.1; echo; echo THE-REASON; exit 3'], 'The agent ended')
      call WaitForAssert({-> assert_match('exit status 3): THE-REASON', s:Screen(buf))}, 5000)
    finally
      call s:Stop(buf, repo)
    endtry
  endfor
endfunc

" The harness gets the name of the terminal it runs in, and nothing that lets
" it act as a part of aVim.
func Test_avim_session_helper_environment()
  let repo = s:Repo()
  let buf = 0
  try
    let buf = s:StartHarness(repo, [
          \ 'echo "TERM=$TERM. COLOR=$COLORTERM."',
          \ 'env | grep -c "^AVIM_\(COMP\|AGENT\|HELPER\)" | sed "s/^/COUNT=/"',
          \ 'exec sleep 9999'], 'COUNT=')
    call assert_match('TERM=xterm-256color\. COLOR=truecolor\.', s:Screen(buf))
    call assert_match('COUNT=0', s:Screen(buf))
  finally
    call s:Stop(buf, repo)
  endtry
endfunc

" A harness that never stops writing does not keep CTRL-C waiting.
func Test_avim_session_helper_flood()
  let repo = s:Repo()
  let buf = 0
  try
    let buf = s:StartHarness(repo, [
          \ 'trap ''echo; echo STOPPED; exec sleep 9999'' INT',
          \ 'while :; do echo FLOOD FLOOD FLOOD; done'], 'FLOOD')
    call s:EnterInput(buf)
    call term_sendkeys(buf, "\<C-C>")
    call WaitForAssert({-> assert_match('STOPPED', s:Screen(buf))}, 5000)
    call s:LeaveInput(buf)
  finally
    call s:Stop(buf, repo)
  endtry
endfunc

" The panels are not painted over what the editor shows on top of them:
" messages, the completion menu and another tab page.
func Test_avim_session_helper_covered()
  let repo = s:Repo()
  let buf = 0
  try
    let buf = s:StartHarness(repo, [
          \ 'i=0; while :; do i=$((i+1)); printf ''\033[HAGENT%d \033[K'' $i; sleep 0.02; done'],
          \ 'AGENT\d', ['--cmd', 'set wildmenu wildoptions=pum'])
    " from the Diff Explorer, both helper panels do not have the cursor
    call term_sendkeys(buf, "\<Tab>\<Tab>")
    call WaitForAssert({-> assert_equal('#6c6c6c', s:WordFg(buf, 'AGENT'))}, 5000)
    call term_sendkeys(buf, ":for i in range(40) | echo 'MESSAGE' .. i | endfor\<CR>")
    call WaitForAssert({-> assert_match('-- More --\|Press ENTER', s:Screen(buf))}, 5000)
    " longer than it takes the Diff Explorer to refresh, that took them away
    for i in range(12)
      sleep 200m
      call assert_match('MESSAGE5\>', s:Screen(buf))
      call assert_notmatch('AGENT\d', s:Screen(buf))
    endfor
    call term_sendkeys(buf, 'q')
    call term_sendkeys(buf, "\<CR>")
    call WaitForAssert({-> assert_match('AGENT\d', s:Screen(buf))}, 5000)
    call WaitForAssert({-> assert_notmatch('MESSAGE', s:Screen(buf))}, 5000)

    " The menu goes over the Built-In Terminal.
    call term_sendkeys(buf, ":silent! silent! silent! silent! set wrap\<Tab>")
    call WaitForAssert({-> assert_match(' wrapscan ', s:Screen(buf))}, 5000)
    for i in range(5)
      sleep 50m
      call assert_match(' wrapscan ', s:Screen(buf))
    endfor
    call term_sendkeys(buf, "\<C-U>\<Esc>")
    call WaitForAssert({-> assert_notmatch(' wrapscan ', s:Screen(buf))}, 5000)

    call term_sendkeys(buf, ":tabnew\<CR>")
    call WaitForAssert({-> assert_notmatch('AGENT\d', s:Screen(buf))}, 5000)
    call term_sendkeys(buf, ":tabclose\<CR>")
    call WaitForAssert({-> assert_match('AGENT\d', s:Screen(buf))}, 5000)
  finally
    call s:Stop(buf, repo)
  endtry
endfunc

" The matchparen plugin highlighted a parenthesis of the shell.  Other text
" that came in its place was highlighted too.
func Test_avim_session_helper_matchparen()
  let repo = s:Repo()
  let buf = 0
  try
    let buf = s:StartHarness(repo, [
          \ 'stty raw -echo; printf ''\033[H(READY)\033[H''; head -c 1 > /dev/null',
          \ 'printf ''\033[HOTHERTEXT''; exec sleep 9999'], '(READY)')
    call s:EnterInput(buf)
    call s:LeaveInput(buf)
    call term_sendkeys(buf, 'lh')
    sleep 100m
    call s:EnterInput(buf)
    call term_sendkeys(buf, "x")
    call WaitForAssert({-> assert_match('OTHERTEXT', s:Screen(buf))}, 5000)
    let want = s:WordFg(buf, 'OTHERTEXT')
    call s:LeaveInput(buf)
    call WaitForAssert({-> assert_equal(want, s:WordFg(buf, 'OTHERTEXT'))}, 5000)
    sleep 100m
    call assert_equal(want, s:WordFg(buf, 'OTHERTEXT'))
  finally
    call s:Stop(buf, repo)
  endtry
endfunc

" Ending the shell in Input Mode starts another one, and what is typed in the
" meantime is for that one.
func Test_avim_session_shell_restart_keeps_keys()
  let repo = s:Repo()
  let buf = 0
  let save_shell = $SHELL
  try
    let $SHELL = '/bin/sh'
    let buf = s:StartHarness(repo, ['echo READY; exec sleep 9999'], 'READY')
    " a shell that ends at once is not started again
    sleep 3100m
    call term_sendkeys(buf, "\<Tab>")
    call s:EnterInput(buf)
    call term_sendkeys(buf, "exit\<CR>")
    sleep 20m
    call term_sendkeys(buf, "echo AGAIN$((20+2))\<CR>")
    call WaitForAssert({-> assert_match('AGAIN22', s:Screen(buf))}, 5000)
    call assert_match('Input Mode', s:Screen(buf))
  finally
    let $SHELL = save_shell
    call s:Stop(buf, repo)
  endtry
endfunc

" CTRL-` goes to the shell from the Agent and from a file that is being typed
" in, with the terminal shown or hidden.  What is typed next is for the shell.
func Test_avim_session_terminal_key()
  let repo = s:Repo()
  call writefile(['one'], repo .. '/a.txt')
  let buf = 0
  let save_shell = $SHELL
  try
    let $SHELL = '/bin/sh'
    let buf = s:StartHarness(repo, ['stty raw -echo; printf ''READY:''; exec cat -v'], 'READY:')
    let n = 10
    for key in ["\<Esc>[96;5u", "\<Esc>[27;5;96~"]
      for hidden in [0, 1]
        if hidden
          call term_sendkeys(buf, ' t')
          call WaitForAssert({-> assert_notmatch('MARK', s:Screen(buf))}, 5000)
        endif
        call s:EnterInput(buf)
        call term_sendkeys(buf, 'x')
        let n += 1
        call term_sendkeys(buf, key .. "echo MARK$((" .. n .. "+0))\<CR>")
        call WaitForAssert({-> assert_match('MARK' .. n, s:Screen(buf))}, 5000)
        call WaitForAssert({-> assert_match('Input Mode', s:Screen(buf))}, 5000)
        " The Agent got only its own key, and is still drawn.
        call assert_match('READY:x\+\_s', s:Screen(buf))
        call assert_notmatch('READY:x*[^x[:space:]]', s:Screen(buf))
        call s:LeaveInput(buf)
        call term_sendkeys(buf, ' m')
      endfor
    endfor

    call term_sendkeys(buf, ":e a.txt\<CR>")
    call WaitForAssert({-> assert_match('one', s:Screen(buf))}, 5000)
    call term_sendkeys(buf, "Atyped\<Esc>[96;5uecho MARK$((20+2))\<CR>")
    call WaitForAssert({-> assert_match('MARK22', s:Screen(buf))}, 5000)
    call assert_match('onetyped\_s', s:Screen(buf))
  finally
    let $SHELL = save_shell
    call s:Stop(buf, repo)
  endtry
endfunc

" CTRL-` while typing in the shell hides it and goes to the Agent, in Standard
" Mode, also when a file is shown.  In Standard Mode in the terminal it does not
" hide it, also right after another key left Input Mode.
func Test_avim_session_terminal_key_hides()
  let repo = s:Repo()
  let buf = 0
  let save_shell = $SHELL
  try
    let $SHELL = '/bin/sh'
    let buf = s:StartHarness(repo, ['stty raw -echo; printf ''READY:''; exec cat -v'], 'READY:')
    let n = 10
    let typed = ''
    for key in ["\<Esc>[96;5u", "\<Esc>[27;5;96~"]
      for where in ['agent', 'file', 'agent']
        if where == 'file'
          call term_sendkeys(buf, ":e a.txt\<CR>")
          call WaitForAssert({-> assert_notmatch('READY:', s:Screen(buf))}, 5000)
        endif
        let n += 1
        call term_sendkeys(buf, key .. "echo MARK$((" .. n .. "+0))\<CR>")
        call WaitForAssert({-> assert_match('MARK' .. n, s:Screen(buf))}, 5000)
        call WaitForAssert({-> assert_match('Input Mode', s:Screen(buf))}, 5000)

        call term_sendkeys(buf, key)
        call WaitForAssert({-> assert_notmatch('MARK', s:Screen(buf))}, 5000)
        call WaitForAssert({-> assert_match('Standard Mode', s:Screen(buf))}, 5000)
        call WaitForAssert({-> assert_match('READY:' .. typed .. '\_s', s:Screen(buf))}, 5000)
        " The cursor is in the Agent: "i" types there.
        call s:EnterInput(buf)
        call term_sendkeys(buf, 'x')
        let typed ..= 'x'
        call WaitForAssert({-> assert_match('READY:' .. typed .. '\_s', s:Screen(buf))}, 5000)
        call s:LeaveInput(buf)
      endfor
    endfor

    " The same shell is back, with what was typed there.
    call term_sendkeys(buf, "\<Esc>[96;5u")
    call WaitForAssert({-> assert_match('MARK' .. n, s:Screen(buf))}, 5000)
    call WaitForAssert({-> assert_match('Input Mode', s:Screen(buf))}, 5000)
    for leave in ["\<C-]>", "\<Esc>[27;5u"]
      let n += 1
      call term_sendkeys(buf, leave .. "\<Esc>[96;5uecho MARK$((" .. n .. "+0))\<CR>")
      call WaitForAssert({-> assert_match('MARK' .. n, s:Screen(buf))}, 5000)
      call WaitForAssert({-> assert_match('Input Mode', s:Screen(buf))}, 5000)
    endfor
  finally
    let $SHELL = save_shell
    call s:Stop(buf, repo)
  endtry
endfunc

" The Agent goes on drawing after CTRL-` took the keys away from it.
func Test_avim_session_terminal_key_agent_draws()
  let repo = s:Repo()
  let buf = 0
  try
    let buf = s:StartHarness(repo, [
          \ 'i=0; while :; do i=$((i+1)); printf "\rTICK$i."; sleep 0.05; done'], 'TICK')
    for i in range(5)
      call s:EnterInput(buf)
      call term_sendkeys(buf, "\<Esc>[96;5u")
      call TermWait(buf, 300)
      let was = str2nr(matchstr(s:Screen(buf), 'TICK\zs\d\+'))
      call WaitForAssert({-> assert_true(str2nr(matchstr(s:Screen(buf), 'TICK\zs\d\+')) > was + 5)}, 5000)
      call assert_match('Input Mode', s:Screen(buf))
      call s:LeaveInput(buf)
      call term_sendkeys(buf, ' m')
    endfor
  finally
    call s:Stop(buf, repo)
  endtry
endfunc

" The Agent starts in Standard Mode.  CTRL-] there, and after leaving Input
" Mode, must not swallow the <Space> of the next key.
func Test_avim_session_leave_key_twice()
  CheckUnix
  CheckFeature terminal
  let repo = s:Repo()
  let buf = 0
  try
    let buf = s:StartHarness(repo, ['echo HELPER-PROBE', 'exec sleep 9999'],
          \ 'HELPER-PROBE')
    call term_sendkeys(buf, "\<C-]>")
    call TermWait(buf, 300)
    call term_sendkeys(buf, ' f')
    call WaitForAssert({-> assert_match('File Explorer', s:Screen(buf))}, 10000)
    call assert_notmatch('Press ENTER', s:Screen(buf))

    " the ways a terminal that reports keys in full sends it
    for key in ["\<Esc>[27;5;93~", "\<Esc>[93;5u"]
      call term_sendkeys(buf, ' d')
      call WaitForAssert({-> assert_match('Diff Explorer', s:Screen(buf))}, 10000)
      call term_sendkeys(buf, key)
      call TermWait(buf, 300)
      call term_sendkeys(buf, ' f')
      call WaitForAssert({-> assert_match('File Explorer', s:Screen(buf))}, 10000)
      call assert_notmatch('Press ENTER', s:Screen(buf))
    endfor

    call term_sendkeys(buf, ' m')
    call WaitForAssert({-> assert_match('Diff Explorer\|File Explorer', s:Screen(buf))}, 10000)
    call s:EnterInput(buf)
    call s:LeaveInput(buf)
    call term_sendkeys(buf, "\<C-]>")
    call TermWait(buf, 300)
    call term_sendkeys(buf, ' d')
    call WaitForAssert({-> assert_match('Diff Explorer', s:Screen(buf))}, 10000)
    call assert_notmatch('Press ENTER', s:Screen(buf))
  finally
    call s:Stop(buf, repo)
  endtry
endfunc

func Test_avim_session_names()
  call assert_equal('new', fullcommand('new'))
  call assert_equal('newsession', fullcommand('news'))
  call assert_equal('newsession', fullcommand('newsession'))
  call assert_equal('set', fullcommand('se'))
  call assert_equal('search', fullcommand('sea'))
  call assert_equal('session', fullcommand('ses'))
  call assert_equal('session', fullcommand('session'))
  call assert_equal('close', fullcommand('clo'))
  call assert_equal('close', fullcommand('close'))
  call assert_equal('closesession', fullcommand('closes'))
  call assert_equal('closesession', fullcommand('closesession'))
endfunc

func Test_avim_newsession_not_git()
  let dir = tempname()
  call mkdir(dir, 'p')
  let save = getcwd()
  exe 'cd ' .. fnameescape(dir)
  try
    call assert_match('not a git repository', execute('newsession'))
  finally
    exe 'cd ' .. fnameescape(save)
    call delete(dir, 'rf')
  endtry
endfunc

func Test_avim_session_accent()
  colorscheme avim
  call avim#colors#ResetAccent()
  call avim#colors#DefineUI()
  call assert_equal('#b7c83d', hlget('AvimRibbon')[0].guibg)
  call assert_equal('149', hlget('AvimRibbon')[0].ctermbg)
  call assert_equal('#16181d', hlget('Normal')[0].guibg)

  call avim#colors#UseAccent('#61afef')
  call avim#colors#DefineUI()
  call assert_equal('#61afef', hlget('AvimRibbon')[0].guibg)
  call assert_equal('75', hlget('AvimRibbon')[0].ctermbg)
  call assert_equal('#16181d', hlget('Normal')[0].guibg)
  call avim#colors#DefineDialog()
  call assert_equal('#61afef', hlget('AvimDlgBorder')[0].guifg)
  call assert_equal('#1e2127', hlget('AvimDlgNormal')[0].guibg)
  call assert_equal('#04200a', hlget('AvimDlgSel')[0].guifg)
  call assert_equal('#16181d', hlget('Normal')[0].guibg)

  call setenv('AVIM_SESSION_ACCENT', '#e06c75')
  call avim#colors#UseEnvAccent()
  call avim#colors#DefineUI()
  call assert_equal('#e06c75', hlget('AvimRibbon')[0].guibg)
  call assert_true(index(avim#colors#AccentList(), '#e06c75') >= 0)

  call avim#colors#UseAccent('not-a-color')
  call avim#colors#ResetAccent()
  call avim#colors#DefineUI()
  call assert_equal('#b7c83d', hlget('AvimRibbon')[0].guibg)
  call assert_equal('#16181d', hlget('Normal')[0].guibg)
endfunc

func Test_avim_session_explorer()
  CheckFeature terminal
  if &columns < 80 || &lines < 16
    throw 'Skipped: screen too small'
  endif
  " The panels, with a shell in place of the agent.
  let g:avim_harness = &shell
  call avim#session#Reset()
  call avim#Setup()
  try
    " More sessions than the screen has lines, and a name too long to fit.
    let long = 'feature/' .. repeat('x', 60)
    let rows = ["1\tSession 1\t-\t1\t/tmp/one", "2\t" .. long .. "\t-\t0\t/tmp/two"]
    for i in range(3, 80)
      call add(rows, i .. "\tSession " .. i .. "\t-\t0\t/tmp/" .. i)
    endfor
    call avim#session#SetRows(rows)
    call avim#session#Open()
    call assert_equal('sessions', b:avim_view)
    call assert_equal(3, line('.'))
    call assert_match('Session Explorer (80)', getline(1))
    call assert_match('^ \* Session 1 ', getline(3))
    call assert_match('feature/x*[…>] *$', getline(4))
    call assert_true(strdisplaywidth(getline(4)) <= winwidth(0))

    " the list scrolls with the cursor
    normal! G
    redraw
    call assert_match('Session 80', getline('.'))
    call assert_true(line('w0') > 1)

    " a new list keeps the cursor on the same session
    call avim#session#SetRows(rows[: 40])
    call avim#session#SetRows(rows)
    call assert_match('Session 4', getline('.'))

    " choosing asks the parent for the session, with its list
    call cursor(5, 1)
    call feedkeys("\<CR>", 'xt')
    call assert_equal('ATTACH 3 list', avim#session#LastCmd())
    call feedkeys("]w", 'xt')
    call assert_equal('ATTACH 2 list', avim#session#LastCmd())

    " elsewhere "]w" leaves the other session as it is
    call avim#Goto('main')
    call feedkeys("]w", 'xt')
    call assert_equal('ATTACH 2', avim#session#LastCmd())

    " chosen elsewhere: the Agent is shown, the file stays open, the cursor
    " is in the list on this session
    call avim#GotoView('diff')
    let agent = winbufnr(win_getid(winnr('$')))
    call feedkeys(" n", 'xt')
    let file = bufnr()
    call avim#GotoView('files')
    call avim#session#Feed('SHOW sessions')
    call WaitForAssert({-> assert_equal('sessions', get(b:, 'avim_view', ''))})
    call assert_equal(3, line('.'))
    call assert_equal(0, len(win_findbuf(file)))
    call assert_true(bufexists(file))

    " a dialog that waits for an answer is left alone
    call avim#GotoView('files')
    let popup = popup_create('wait', #{filter: {id, key -> 1}})
    call avim#ShowSessions()
    call assert_equal('files', b:avim_view)
    call popup_close(popup)
  finally
    call avim#session#Reset()
    call avim#Release()
    unlet g:avim_harness
    silent! only!
    silent! %bwipe!
  endtry
endfunc

" What the agent of each session does, and its changes, in the Session Explorer.
func Test_avim_session_explorer_status()
  CheckFeature terminal
  if &columns < 80 || &lines < 16
    throw 'Skipped: screen too small'
  endif
  let g:avim_harness = &shell
  call avim#session#Reset()
  call avim#Setup()
  try
    call avim#session#Open()
    let width = winwidth(0) - getwininfo(win_getid())[0].textoff
    let long = 'feature/' .. repeat('x', width - 16)
    let rows = ["1\tSession 1\t-\t1\t/tmp/1\t1\t0\t0\t0",
          \ "2\tnone\t-\t0\t/tmp/2\t0\t0\t0\t2",
          \ "3\tbusy\t-\t0\t/tmp/3\t2\t12\t3\t0",
          \ "4\tlook\t-\t0\t/tmp/4\t3\t1\t0\t4",
          \ "5\t" .. long .. "\t-\t0\t/tmp/5\t3\t123\t45\t6",
          \ "6\told\t-\t0\t/tmp/6"]
    call avim#session#SetRows(rows)
    call assert_match('^ \* Session 1 *$', getline(3))
    call assert_match('^   none  *?2 ○ *$', getline(4))
    call assert_match('^   busy  *+12 -3 » *$', getline(5))
    call assert_match('^   look  *+1 -0 ?4 ● *$', getline(6))
    " the name goes before the counts, the mark is always there
    call assert_match('^   ' .. long .. ' *● *$', getline(7))
    call assert_match('^   old *$', getline(8))
    for lnum in range(3, 8)
      call assert_equal(width, strdisplaywidth(getline(lnum)))
    endfor
    " what was left out is in the command line
    call cursor(7, 1)
    call assert_match(long .. ' +123 -45 ?6', execute('doautocmd CursorMoved'))
    call cursor(5, 1)
    call assert_equal('', trim(execute('doautocmd CursorMoved')))

    " the next one that needs a look, from any panel
    call feedkeys(' a', 'xt')
    call assert_equal('ATTACH 4 list', avim#session#LastCmd())
    call avim#Goto('main')
    call avim#session#SetRows([rows[4]] + [substitute(rows[0], '\t0\t/', '\t1\t/', '')])
    call feedkeys(' a', 'xt')
    call assert_equal('ATTACH 5 list', avim#session#LastCmd())

    call avim#session#Reset()
    call avim#session#SetRows(rows[: 2])
    call assert_match('no other session needs a look', execute('call avim#session#NextLook()'))
    call assert_equal('', avim#session#LastCmd())
  finally
    call avim#session#Reset()
    call avim#Release()
    unlet g:avim_harness
    silent! only!
    silent! %bwipe!
  endtry
endfunc

" The agent of a session that is not on the screen works, stops, rings the bell
" and ends.  The other session shows it.
func Test_avim_session_agent_status()
  let repo = s:Repo()
  let ctl = tempname()
  let buf = 0
  try
    call mkdir(ctl, 'p')
    " Writes while there is a file with the name of the directory.
    call writefile(['me=${PWD##*/}; echo READY',
          \ 'while :; do',
          \ 'if [ -f $me.work ]; then printf "\r$RANDOM$(date +%N)"; fi',
          \ 'if [ -f $me.bell ]; then rm $me.bell; printf "\a"; fi',
          \ 'if [ -f $me.end ]; then exit; fi',
          \ 'sleep 0.1; done']->map({_, l -> substitute(l, '\$me\.', ctl .. '/$me.', 'g')}),
          \ ctl .. '/agent.sh')
    let buf = s:StartHarness(repo, [''], 'aVim', ['--cmd',
          \ 'let g:avim_harness = "sh ' .. ctl .. '/agent.sh"'])
    call s:See(buf, 'READY')
    call s:NewSession(buf, 'second')
    call s:See(buf, 'READY')
    call s:ToFirst(buf)
    call term_sendkeys(buf, ' w')
    call s:See(buf, '\* Session 1')
    " one line that is written once is not work
    call assert_match('   second *│', s:Screen(buf))

    " its changes
    let wt = s:Worktree(repo)
    call writefile(['two', 'three'], wt .. '/a.txt')
    call writefile(['new'], wt .. '/b.txt')
    call s:See(buf, '   second  *+2 -1 ?1 ')

    call writefile([], ctl .. '/session-2.work')
    call s:See(buf, '   second .*» ')
    call assert_match('\* Session 1 *│', s:Screen(buf))
    call delete(ctl .. '/session-2.work')
    call s:See(buf, '   second .*● ')

    " passing by does not count as a look
    let start = reltime()
    call term_sendkeys(buf, ']w')
    call WaitForAssert({-> assert_match('aVim  second', term_getline(buf, 1))}, 10000)
    call s:ToFirst(buf)
    if reltimefloat(reltime(start)) < 0.9
      sleep 300m
      call assert_match('   second .*● ', s:Screen(buf))
    else
      " This took so long that it was a look.
      call writefile([], ctl .. '/session-2.bell')
      call s:See(buf, '   second .*● ')
    endif

    " going there does
    call term_sendkeys(buf, ' a')
    call WaitForAssert({-> assert_match('aVim  second', term_getline(buf, 1))}, 10000)
    sleep 1200m
    call assert_notmatch('second .*●', s:Screen(buf))
    call s:ToFirst(buf)
    call s:See(buf, '   second  *+2 -1 ?1   *│')

    " the bell of a quiet agent
    call writefile([], ctl .. '/session-2.bell')
    call s:See(buf, '   second .*● ')

    " it starts again by itself, and ends
    call writefile([], ctl .. '/session-2.work')
    call s:See(buf, '   second .*» ')
    call term_sendkeys(buf, ' a')
    call s:See(buf, 'no other session needs a look')
    call writefile([], ctl .. '/session-2.end')
    call s:See(buf, '   second .*● ')
    call term_sendkeys(buf, ' a')
    call WaitForAssert({-> assert_match('aVim  second', term_getline(buf, 1))}, 10000)
    call s:See(buf, 'second .*○ ')
  finally
    call s:Stop(buf, repo)
    call delete(ctl, 'rf')
  endtry
endfunc

" Typing in the agent, which echoes the keys, is not work.
func Test_avim_session_agent_status_typing()
  let repo = s:Repo()
  let buf = 0
  try
    let buf = s:StartHarness(repo, ['echo READY', 'exec cat'], 'READY')
    call term_sendkeys(buf, ' w')
    call s:See(buf, '\* Session 1 ')
    call term_sendkeys(buf, ' m')
    call s:EnterInput(buf)
    for i in range(25)
      call term_sendkeys(buf, 'x')
      sleep 100m
      call assert_notmatch('Session 1 .*»', s:Screen(buf))
    endfor
    call s:See(buf, 'xxxxx')
  finally
    call s:Stop(buf, repo)
  endtry
endfunc

" SIGWINCH is how a session is told to draw everything when it is switched to.
" It was dropped when it arrived while the screen was being updated.
func Test_avim_session_redraw_while_updating()
  CheckRunVimInTerminal
  let lines =<< trim END
    call setline(1, 'some text')
    let [g:armed, g:text] = [0, 'status']
    func Status()
      if g:armed
        let g:armed = 0
        let g:text = 'drawn'
        call system('kill -WINCH ' .. getpid())
        call getchar(0)
      endif
      return g:text
    endfunc
    set laststatus=2 statusline=%{Status()}
    nnoremap X <Cmd>let g:armed = 1 <Bar> call echoraw("\e[2J") <Bar> redrawstatus<CR>
  END
  call writefile(lines, 'XwinchUpdating', 'D')
  let buf = RunVimInTerminal('-S XwinchUpdating', #{rows: 8})
  call WaitForAssert({-> assert_equal('some text', term_getline(buf, 1))})
  call term_sendkeys(buf, 'X')
  call WaitForAssert({-> assert_match('^drawn', term_getline(buf, 7))})
  call WaitForAssert({-> assert_equal('some text', term_getline(buf, 1))})
  call StopVimInTerminal(buf)
endfunc

" The dialog for a new session asks for its name, which is the new branch.
func Test_avim_session_name_dialog()
  CheckUnix
  CheckFeature terminal
  let repo = s:Repo()
  let buf = 0
  try
    call system('git -C ' .. shellescape(repo) .. ' branch taken')
    let buf = s:Start(repo)
    call WaitForAssert({-> assert_match('aVim', term_getline(buf, 1))}, 20000)
    call term_sendkeys(buf, "\<C-\>\<C-N>:newsession\<CR>")
    " the buttons are drawn last, the dialog is all there with them
    call WaitForAssert({-> assert_match('Create      Cancel', s:Screen(buf))}, 10000)
    call assert_match('New session', s:Screen(buf))
    call assert_match('Session name (also its git branch)', s:Screen(buf))

    " each refused name leaves the dialog there, with the reason
    for [typed, reason] in [
          \ ['', 'Type a session name.'],
          \ ['taken', 'That branch already exists.'],
          \ ['two words', 'Not a valid branch name.'],
          \ ['a..b', 'Not a valid branch name.'],
          \ ['-D', 'Not a valid branch name.'],
          \ ['HEAD', 'Not a valid branch name.'],
          \ ['Avim/Session-7', 'That name is reserved by aVim.'],
          \ [repeat('x', 128), 'That name is too long.'],
          \ ]
      call term_sendkeys(buf, "\<C-E>\<C-U>" .. typed .. "\<CR>")
      call WaitForAssert({-> assert_match(reason, s:Screen(buf), typed)}, 10000)
    endfor
    call assert_false(isdirectory(s:Worktree(repo)))

    " Cancel makes nothing
    call term_sendkeys(buf, "\<Esc>")
    call WaitForAssert({-> assert_notmatch('New session', s:Screen(buf))}, 10000)
    call term_sendkeys(buf, ":newsession\<CR>")
    call WaitForAssert({-> assert_match('New session', s:Screen(buf))}, 10000)
    call term_sendkeys(buf, "left\<Tab>\<Tab>\<CR>")
    call WaitForAssert({-> assert_notmatch('New session', s:Screen(buf))}, 10000)
    call assert_true(s:BranchGone(repo, 'left'))

    " a name with a "/" and a "%", shown as it is
    call term_sendkeys(buf, ":newsession\<CR>")
    call WaitForAssert({-> assert_match('New session', s:Screen(buf))}, 10000)
    call term_sendkeys(buf, "fix/100%-done\<CR>")
    call WaitForAssert({-> assert_match('aVim  fix/100%-done', term_getline(buf, 1))}, 20000)
    let wt = s:Worktree(repo)
    call assert_equal("fix/100%-done\n",
          \ system('git -C ' .. shellescape(wt) .. ' symbolic-ref --short HEAD'))
    call assert_equal('fix/100%-done ' .. resolve(fnamemodify(wt, ':h')) .. "/session-2\n",
          \ system('git -C ' .. shellescape(repo)
          \ .. ' config branch.fix/100%-done.avimsession'))
    call assert_true(s:BranchGone(repo))
    call term_sendkeys(buf, "\<C-\>\<C-N>\<Space>w")
    call WaitForAssert({-> assert_match('\* fix/100%-done', s:Screen(buf))}, 10000)
    " choosing Session 1 and back keeps the cursor in the list
    call term_sendkeys(buf, "k\<CR>")
    call WaitForAssert({-> assert_notmatch('aVim  fix', term_getline(buf, 1))}, 20000)
    call WaitForAssert({-> assert_match('\* Session 1', s:Screen(buf))}, 10000)
    call term_sendkeys(buf, "j\<CR>")
    call WaitForAssert({-> assert_match('aVim  fix/100%-done', term_getline(buf, 1))}, 20000)
    call WaitForAssert({-> assert_match('\* fix/100%-done', s:Screen(buf))}, 10000)
    call term_sendkeys(buf, "\<Space>d")
    call WaitForAssert({-> assert_match('Diff Explorer', s:Screen(buf))}, 10000)

    " closing it removes the branch and the record with it
    call term_sendkeys(buf, ":closesession\<CR>")
    " a frame can be read while it is drawn, wait for each part
    call WaitForAssert({-> assert_match('Are you sure', s:Screen(buf))}, 10000)
    call WaitForAssert({-> assert_match('branch will be deleted:', s:Screen(buf))}, 10000)
    call WaitForAssert({-> assert_match('│ fix/100%-done ', s:Screen(buf))}, 10000)
    call term_sendkeys(buf, 'y')
    call WaitForAssert({-> assert_true(!isdirectory(wt) && s:BranchGone(repo, 'fix/100%-done'))}, 10000)
    call assert_equal('', system('git -C ' .. shellescape(repo)
          \ .. ' config --get-regexp avimsession'))
    call assert_false(s:BranchGone(repo, 'taken'))
  finally
    call s:Stop(buf, repo)
  endtry
endfunc

" Start aVim, make the session "name" and end aVim the hard way.
func s:LeaveNamed(repo, name)
  let buf = s:Start(a:repo)
  call WaitForAssert({-> assert_match('aVim', term_getline(buf, 1))}, 20000)
  call term_sendkeys(buf, "\<C-\>\<C-N>:newsession " .. a:name .. "\<CR>")
  call WaitForAssert({-> assert_match(a:name, term_getline(buf, 1))}, 20000)
  call writefile(['still here'], s:Worktree(a:repo) .. '/keep.txt')
  call system('kill -TERM ' .. s:Parent(buf))
  call WaitForAssert({-> assert_match('finished', term_getstatus(buf))}, 10000)
  exe 'bwipe!' buf
endfunc

" A named session that was left behind is offered under its name.  Yes brings
" it back, also when its directory is gone.  No removes its branch.
func Test_avim_session_stale_named()
  CheckUnix
  CheckFeature terminal
  for [gone, answer] in [[0, 'y'], [1, 'y'], [0, 'n'], [1, 'n']]
    let msg = 'gone=' .. gone .. ' answer=' .. answer
    let repo = s:Repo()
    let buf = 0
    try
      call s:LeaveNamed(repo, 'topic/login')
      let wt = s:Worktree(repo)
      if gone
        call delete(wt, 'rf')
      endif
      let buf = s:Start(repo)
      call WaitForAssert({-> assert_match('Restore them', s:Screen(buf))}, 20000)
      call assert_match('topic/login', s:Screen(buf), msg)
      if answer == 'y'
        call term_sendkeys(buf, answer)
      else
        call s:DeleteStale(buf)
      endif
      call WaitForAssert({-> assert_notmatch('Restore them', s:Screen(buf))}, 10000)
      if answer == 'y'
        call term_sendkeys(buf, "\<C-\>\<C-N>\<Space>w")
        call WaitForAssert({-> assert_match('topic/login', s:Screen(buf))}, 10000)
        call assert_equal("topic/login\n",
              \ system('git -C ' .. shellescape(wt) .. ' symbolic-ref --short HEAD'), msg)
        " the files of a directory that was removed by hand are gone
        call assert_equal(!gone, filereadable(wt .. '/keep.txt'), msg)
      else
        call WaitForAssert({-> assert_true(!isdirectory(wt)
              \ && s:BranchGone(repo, 'topic/login'), msg)}, 10000)
      endif
    finally
      call s:Stop(buf, repo)
      call system('git -C ' .. shellescape(repo) .. ' branch -D topic/login')
    endtry
  endfor
endfunc

" Only the branch a session made is removed.  A branch that was renamed, or
" copied, has taken the record along and is left alone.
func Test_avim_session_stale_renamed()
  CheckUnix
  CheckFeature terminal
  let repo = s:Repo()
  let buf = 0
  try
    call s:LeaveNamed(repo, 'mine')
    let wt = s:Worktree(repo)
    call system('git -C ' .. shellescape(wt) .. ' branch -c mine copy')
    call system('git -C ' .. shellescape(wt) .. ' branch -m mine kept')
    let buf = s:Start(repo)
    call WaitForAssert({-> assert_match('Restore them', s:Screen(buf))}, 20000)
    call assert_match('Session 2', s:Screen(buf))
    call s:DeleteStale(buf)
    call WaitForAssert({-> assert_false(isdirectory(wt))}, 10000)
    call assert_false(s:BranchGone(repo, 'kept'))
    call assert_false(s:BranchGone(repo, 'copy'))
  finally
    call s:Stop(buf, repo)
  endtry
endfunc

" A number whose directory is gone still belongs to its session.
func Test_avim_session_number_recorded()
  CheckUnix
  CheckFeature terminal
  let repo = s:Repo()
  let buf = 0
  try
    let wt = s:Worktree(repo)
    let buf = s:Start(repo)
    call WaitForAssert({-> assert_match('aVim', term_getline(buf, 1))}, 20000)
    " After the start, which would offer it as stale.
    let other = resolve(fnamemodify(repo, ':p:h')) .. '.sessions/session-2'
    call system('git -C ' .. shellescape(repo) .. ' branch older')
    call system('git -C ' .. shellescape(repo)
          \ .. ' config branch.older.avimsession ' .. shellescape('older ' .. other))
    call term_sendkeys(buf, "\<C-\>\<C-N>:newsession newer\<CR>")
    call WaitForAssert({-> assert_match('newer', term_getline(buf, 1))}, 20000)
    call assert_true(isdirectory(fnamemodify(wt, ':h') .. '/session-3'))
  finally
    call s:Stop(buf, repo)
  endtry
endfunc

func s:Repo()
  let dir = tempname()
  call mkdir(dir, 'p')
  call system('git -C ' .. shellescape(dir) .. ' init -q')
  call writefile(['one'], dir .. '/a.txt')
  call system('git -C ' .. shellescape(dir) .. ' add a.txt')
  call system('git -C ' .. shellescape(dir)
        \ .. ' -c user.name=test -c user.email=test@example.com commit -q -m init')
  return dir
endfunc

func s:Worktree(repo)
  return fnamemodify(a:repo, ':h') .. '/' .. fnamemodify(a:repo, ':t')
        \ .. '.sessions/session-2'
endfunc

" An optional second argument is the directory to start in.
func s:Start(repo, ...)
  " The test runner's $VIMRUNTIME is relative.  The session starts in the
  " repository, so the child needs an absolute path to the runtime.
  let $VIMRUNTIME = fnamemodify($VIMRUNTIME, ':p')
  return term_start([fnamemodify(GetVimProg(), ':p'), '-u', 'NORC', '-N', '-U', 'NONE', '-i', 'NONE',
        \ '--cmd', 'set t_u7=',
        \ '--cmd', 'let g:avim_harness = "exec sleep 9999"'], #{
        \ cwd: a:0 > 0 ? a:1 : a:repo,
        \ term_rows: 24,
        \ term_cols: 100,
        \ })
endfunc

" Answer the dialog at startup with "Delete...", and confirm it.
func s:DeleteStale(buf)
  call term_sendkeys(a:buf, 'd')
  call WaitForAssert({-> assert_match('Delete these sessions?', s:Screen(a:buf))}, 10000)
  " The focus starts on Cancel.
  call term_sendkeys(a:buf, "\<S-Tab>\<CR>")
endfunc

func s:Screen(buf)
  return join(map(range(1, 24), {_, l -> term_getline(a:buf, l)}), "\n")
endfunc

func s:Parent(buf)
  return get(job_info(term_getjob(a:buf)), 'process', 0)
endfunc

" /proc/<pid>/cmdline reports a size of 0, so readblob() returns nothing.
" readfile() reads until EOF.  NULs between arguments are dropped; the
" --avim-compositor argument itself stays intact.  ps command= truncates.
func s:Cmdline(pid)
  return join(readfile('/proc/' .. a:pid .. '/cmdline', 'b'), ' ')
endfunc

func s:Kids(parent)
  let kids = []
  let s:kid_dump = []
  if a:parent <= 1
    return kids
  endif
  for stpath in glob('/proc/[0-9]*/status', 0, 1)
    let pid = str2nr(matchstr(stpath, '/proc/\zs\d\+'))
    if pid <= 1
      continue
    endif
    let ppid = 0
    try
      for line in readfile(stpath)
        if line =~# '^PPid:'
          let ppid = str2nr(matchstr(line, '\d\+'))
          break
        endif
      endfor
    catch
      continue
    endtry
    if ppid != a:parent
      continue
    endif
    let cmd = ''
    try
      let cmd = s:Cmdline(pid)
    catch
      let cmd = '?'
    endtry
    call add(s:kid_dump, pid .. ' ' .. cmd)
    if cmd =~# '--avim-compositor'
      call add(kids, pid)
    endif
  endfor
  return kids
endfunc

func s:Stop(buf, repo)
  let parent = s:Parent(a:buf)
  if parent > 1
    call system('kill -TERM ' .. parent)
    call WaitFor({-> term_getstatus(a:buf) =~# 'finished'}, 5000)
    if term_getstatus(a:buf) !~# 'finished'
      call system('kill -KILL ' .. parent)
    endif
  endif
  let wt = s:Worktree(a:repo)
  call system('git -C ' .. shellescape(a:repo) .. ' worktree remove --force '
        \ .. shellescape(wt))
  call system('git -C ' .. shellescape(a:repo) .. ' branch -D avim/session-2')
  call delete(fnamemodify(wt, ':h'), 'rf')
  if a:buf > 0 && bufexists(a:buf)
    exe a:buf .. 'bwipe!'
  endif
  call delete(a:repo, 'rf')
endfunc

" Closing the terminal leaves a later session's files for the next start.
func Test_avim_session_hangup_keeps()
  CheckUnix
  CheckFeature terminal
  let repo = s:Repo()
  let buf = 0
  let again = 0
  try
    let buf = s:Start(repo)
    call WaitForAssert({-> assert_match('aVim', term_getline(buf, 1))}, 20000)
    call term_sendkeys(buf, "\<C-\>\<C-N>:newsession feature-2\<CR>")
    call WaitForAssert({-> assert_match('feature-2', term_getline(buf, 1))}, 20000)
    let wt = s:Worktree(repo)
    call writefile(['still here'], wt .. '/keep.txt')
    let parent = s:Parent(buf)
    if parent <= 1
      call assert_report('no parent')
      return
    endif
    call system('kill -HUP ' .. parent)
    call WaitForAssert({-> assert_match('finished', term_getstatus(buf))}, 10000)
    call assert_true(filereadable(wt .. '/keep.txt'))
    call assert_false(s:BranchGone(repo, 'feature-2'))
    let again = s:Start(repo)
    call WaitForAssert({-> assert_match('Restore them', s:Screen(again))}, 20000)
    call s:DeleteStale(again)
    call WaitForAssert({-> assert_false(isdirectory(wt))}, 10000)
  finally
    if again > 0
      call s:Stop(again, repo)
      if buf > 0 && bufexists(buf)
        exe buf .. 'bwipe!'
      endif
    else
      call s:Stop(buf, repo)
    endif
  endtry
endfunc

" Killing the parent leaves a later session's files for the next start.
func Test_avim_session_term_keeps()
  CheckUnix
  CheckFeature terminal
  let repo = s:Repo()
  let buf = 0
  let again = 0
  try
    let buf = s:Start(repo)
    call WaitForAssert({-> assert_match('aVim', term_getline(buf, 1))}, 20000)
    call term_sendkeys(buf, "\<C-\>\<C-N>:newsession feature-2\<CR>")
    call WaitForAssert({-> assert_match('feature-2', term_getline(buf, 1))}, 20000)
    let wt = s:Worktree(repo)
    call writefile(['still here'], wt .. '/keep.txt')
    let parent = s:Parent(buf)
    if parent <= 1
      call assert_report('no parent')
      return
    endif
    call system('kill -TERM ' .. parent)
    call WaitForAssert({-> assert_match('finished', term_getstatus(buf))}, 10000)
    call assert_true(filereadable(wt .. '/keep.txt'))
    call assert_true(isdirectory(repo))
    call assert_false(s:BranchGone(repo, 'feature-2'))
    let again = s:Start(repo)
    call WaitForAssert({-> assert_match('Restore them', s:Screen(again))}, 20000)
    call s:DeleteStale(again)
    call WaitForAssert({-> assert_false(isdirectory(wt))}, 10000)
    call assert_true(isdirectory(repo))
  finally
    if again > 0
      call s:Stop(again, repo)
      if buf > 0 && bufexists(buf)
        exe buf .. 'bwipe!'
      endif
    else
      call s:Stop(buf, repo)
    endif
  endtry
endfunc

" A file created in the second worktree is absent from Session 1's status.
" :qa! and :closesession both remove that worktree, dirty or not.
func Test_avim_session_worktree()
  CheckUnix
  CheckFeature terminal
  let repo = s:Repo()
  let buf = 0
  try
    let buf = s:Start(repo)
    call WaitForAssert({-> assert_match('aVim', term_getline(buf, 1))}, 20000)
    call term_sendkeys(buf, "\<C-\>\<C-N>:newsession feature-2\<CR>")
    call WaitForAssert({-> assert_match('feature-2', term_getline(buf, 1))}, 20000)
    let wt = s:Worktree(repo)
    call assert_true(isdirectory(wt), 'missing ' .. wt)
    call writefile(['only here'], wt .. '/only-here.txt')
    let st = system('git -C ' .. shellescape(repo) .. ' status --porcelain')
    call assert_notmatch('only-here', st)
    call term_sendkeys(buf, "\<C-\>\<C-N>:qa!\<CR>")
    call WaitForAssert({-> assert_match('Are you sure', s:Screen(buf))}, 10000)
    call term_sendkeys(buf, 'y')
    call WaitForAssert({-> assert_true(term_getline(buf, 1) =~# 'aVim' && term_getline(buf, 1) !~# 'feature')}, 10000)
    call WaitForAssert({-> assert_false(isdirectory(wt), wt)}, 10000)
    call term_sendkeys(buf, "\<C-\>\<C-N>:newsession feature-2\<CR>")
    call WaitForAssert({-> assert_match('feature-2', term_getline(buf, 1))}, 20000)
    call assert_true(isdirectory(wt), 'missing ' .. wt)
    call writefile(['still here'], wt .. '/only-here.txt')
    call term_sendkeys(buf, "\<C-\>\<C-N>:closesession\<CR>")
    call WaitForAssert({-> assert_match('Are you sure', s:Screen(buf))}, 10000)
    call term_sendkeys(buf, 'y')
    call WaitForAssert({-> assert_true(term_getline(buf, 1) =~# 'aVim' && term_getline(buf, 1) !~# 'feature')}, 10000)
    call WaitForAssert({-> assert_false(isdirectory(wt), wt)}, 10000)
  finally
    call s:Stop(buf, repo)
  endtry
endfunc

" A leftover worktree is offered at startup.  Nothing is deleted by one key.
func Test_avim_session_stale_dialog()
  if &columns < 40 || &lines < 16
    throw 'Skipped: screen too small'
  endif
  call avim#session#Reset()
  call avim#session#Feed('STALE')
  call avim#session#Feed("2\tSession 2")
  call avim#session#Feed("3\tSession 3")
  call avim#session#Feed('END')
  call assert_true(avim#session#StaleOpen())
  let text = join(getbufline(winbufnr(avim#session#StalePopup()), 1, '$'), "\n")
  call assert_match('Stale sessions', text)
  call assert_match('Session 2', text)
  call assert_match('Restore    Keep for later    Delete\.\.\.', text)
  " <Esc>, "n" and "l" keep the sessions, nothing is sent
  for key in ["\<Esc>", 'n', 'l']
    call avim#session#Reset()
    call avim#session#Feed('STALE')
    call avim#session#Feed("2\tSession 2")
    call avim#session#Feed('END')
    call feedkeys(key, 'xt')
    call assert_false(avim#session#StaleOpen())
    call assert_equal('', avim#session#LastCmd())
  endfor
  " "Delete..." only asks what would be lost
  call avim#session#Feed('STALE')
  call avim#session#Feed("2\tSession 2")
  call avim#session#Feed('END')
  call feedkeys("\<Right>\<Right>\<CR>", 'xt')
  call assert_equal('STALEINFO', avim#session#LastCmd())
  " <CR> on the last question does not delete
  call avim#session#Feed('STALEINFO')
  call avim#session#Feed("2\tSession 2\t3\t1\t0\t0")
  call avim#session#Feed('END')
  call assert_equal('delete', avim#quit#Kind())
  let text = join(getbufline(winbufnr(avim#quit#Popup()), 1, '$'), "\n")
  call assert_match('3 uncommitted files\n *1 commit on no other branch', text)
  call feedkeys("\<CR>", 'xt')
  call assert_true(avim#session#StaleOpen())
  call assert_equal('STALEINFO', avim#session#LastCmd())
  call avim#session#Feed('STALEINFO')
  call avim#session#Feed("2\tSession 2\t0\t0\t0\t0")
  call avim#session#Feed('END')
  call feedkeys("\<S-Tab>\<CR>", 'xt')
  call assert_equal('DISCARD', avim#session#LastCmd())
  call avim#session#Reset()
endfunc

" Closing a later session asks before it discards the worktree.
" Enter starts on No, so it cancels.  Session 1 is not asked.
func Test_avim_session_discard_dialog()
  if &columns < 40 || &lines < 16
    throw 'Skipped: screen too small'
  endif
  let save_id = getenv('AVIM_SESSION_ID')
  let save_pid = getenv('AVIM_SESSION_PID')
  let save_name = getenv('AVIM_SESSION_NAME')
  call avim#session#Reset()
  try
    call setenv('AVIM_SESSION_NAME', 'Session 2')
    " The parent marks the editor it started with that editor's pid.
    call setenv('AVIM_SESSION_PID', string(getpid()))
    call setenv('AVIM_SESSION_ID', '1')
    call assert_true(avim#session#ConfirmQuit('qa!'))
    call assert_false(avim#session#DiscardOpen())
    call setenv('AVIM_SESSION_ID', v:null)
    call assert_true(avim#session#ConfirmQuit('qa'))
    " An editor started from the shell inside session 2 inherits the
    " variables but not the pid.  It is not a session and is never asked.
    call setenv('AVIM_SESSION_ID', '2')
    call setenv('AVIM_SESSION_PID', string(getpid() + 1))
    call assert_equal('aVim', avim#session#Ribbon())
    call assert_true(avim#session#ConfirmQuit('qa!'))
    call assert_true(avim#session#ConfirmQuit('wqa'))
    call assert_false(avim#session#DiscardOpen())
    call setenv('AVIM_SESSION_PID', string(getpid()))
    call assert_false(avim#session#ConfirmQuit('qa!'))
    call assert_true(avim#session#DiscardOpen())
    let text = join(getbufline(winbufnr(avim#session#DiscardPopup()), 1, '$'), "\n")
    call assert_match('Close session', text)
    call assert_match('will be discarded', text)
    call assert_match('Are you sure', text)
    call assert_match("branch will be deleted:\navim/session-2\n", text)
    call assert_match('Yes', text)
    call assert_match('No', text)
    call feedkeys("\<CR>", 'xt')
    call assert_false(avim#session#DiscardOpen())
    call assert_false(avim#session#ConfirmQuit('wqa'))
    call feedkeys("n", 'xt')
    call setenv('AVIM_SESSION_NAME', 'feature/search-box')
    call assert_false(avim#session#DiscardOpen())
    call assert_false(avim#session#ConfirmQuit('xa!'))
    let text = join(getbufline(winbufnr(avim#session#DiscardPopup()), 1, '$'), "\n")
    call assert_match("branch will be deleted:\nfeature/search-box\n", text)
    call feedkeys("\<Esc>", 'xt')
    call assert_false(avim#session#DiscardOpen())
  finally
    call setenv('AVIM_SESSION_ID', save_id)
    call setenv('AVIM_SESSION_PID', save_pid)
    call setenv('AVIM_SESSION_NAME', save_name)
    call avim#session#Reset()
  endtry
endfunc

" <Space>q quits, after saving all the files or none.
func Test_avim_session_quit_key()
  CheckFeature terminal
  for how in ['clean', 'cleany', 'save', 'discard']
    let repo = s:Repo()
    let buf = 0
    try
      call writefile(['two'], repo .. '/b.txt')
      let buf = s:Start(repo)
      call WaitForAssert({-> assert_match('Standard Mode', s:Screen(buf))}, 20000)
      if how !~ 'clean'
        for [name, text] in [['a', 'one'], ['b', 'two']]
          call term_sendkeys(buf, $":hide edit {name}.txt\<CR>")
          call WaitForAssert({-> assert_match('1 ' .. text, s:Screen(buf))}, 10000)
          call term_sendkeys(buf, 'Amine')
          call WaitForAssert({-> assert_match(text .. 'mine', s:Screen(buf))}, 10000)
          call term_sendkeys(buf, "\<Esc>")
          call WaitForAssert({-> assert_match('Standard Mode', s:Screen(buf))}, 10000)
        endfor
      endif
      call term_sendkeys(buf, ' q')
      if how =~ 'clean'
        call WaitForAssert({-> assert_match('Quit aVim?.*Yes      No', s:Screen(buf))}, 10000)
        call s:AssertCursor(buf, 0)
        call assert_match('running', term_getstatus(buf))
        call term_sendkeys(buf, how == 'cleany' ? 'y' : "\<CR>")
      else
        call WaitForAssert({-> assert_match('Quit aVim.*a.txt, b.txt.*Keep them?', s:Screen(buf))}, 10000)
        call assert_match('running', term_getstatus(buf))
        call term_sendkeys(buf, how == 'save' ? "\<CR>" : "\<Tab>\<CR>")
      endif
      call WaitForAssert({-> assert_match('finished', term_getstatus(buf))}, 10000)
      call assert_equal(0, job_info(term_getjob(buf)).exitval)
      let end = how == 'save' ? 'mine' : ''
      call assert_equal(['one' .. end], readfile(repo .. '/a.txt'), how)
      call assert_equal(['two' .. end], readfile(repo .. '/b.txt'), how)
    finally
      call s:Stop(buf, repo)
    endtry
  endfor
endfunc

" An aVim without a compositor, started from a shell: quitting from a panel
" gives the shell its cursor back.
func Test_avim_session_quit_cursor()
  CheckFeature terminal
  CheckExecutable sh
  let repo = s:Repo()
  let buf = 0
  try
    let $VIMRUNTIME = fnamemodify($VIMRUNTIME, ':p')
    let cmd = 'AVIM_SESSION_ID=x ' .. shellescape(fnamemodify(GetVimProg(), ':p'))
          \ .. ' -u NORC -N -U NONE -i NONE --cmd "set t_u7="'
          \ .. ' --cmd "let g:avim_harness = \"exec sleep 9999\""; echo BACK; exec cat'
    let buf = term_start(['sh', '-c', cmd], #{cwd: repo, term_rows: 24, term_cols: 100})
    call WaitForAssert({-> assert_match('Input Mode', s:Screen(buf))}, 20000)
    call term_sendkeys(buf, "\<C-\>\<C-N>")
    call WaitForAssert({-> assert_match('Standard Mode', s:Screen(buf))}, 10000)
    call s:AssertCursor(buf, 0)
    call term_sendkeys(buf, ' q')
    call WaitForAssert({-> assert_match('Quit aVim?', s:Screen(buf))}, 10000)
    call term_sendkeys(buf, "\<CR>")
    call WaitForAssert({-> assert_match('BACK', s:Screen(buf))}, 10000)
    call s:AssertCursor(buf, 1)
  finally
    if buf > 0
      call job_stop(term_getjob(buf), 'kill')
      call WaitForAssert({-> assert_match('finished', term_getstatus(buf))}, 5000)
      exe 'bwipe!' buf
    endif
    call delete(repo, 'rf')
  endtry
endfunc

" No leaves the session and its files.  Yes then removes them.
func Test_avim_session_quit_confirm()
  CheckUnix
  CheckFeature terminal
  let repo = s:Repo()
  let buf = 0
  try
    let buf = s:Start(repo)
    call WaitForAssert({-> assert_match('aVim', term_getline(buf, 1))}, 20000)
    call term_sendkeys(buf, "\<C-\>\<C-N>:newsession feature-2\<CR>")
    call WaitForAssert({-> assert_match('feature-2', term_getline(buf, 1))}, 20000)
    let wt = s:Worktree(repo)
    call writefile(['keep me'], wt .. '/keep.txt')
    call term_sendkeys(buf, "\<C-\>\<C-N>:qall!\<CR>")
    call WaitForAssert({-> assert_match('Are you sure', s:Screen(buf))}, 10000)
    call term_sendkeys(buf, 'n')
    call WaitForAssert({-> assert_notmatch('Are you sure', s:Screen(buf))}, 10000)
    call assert_true(filereadable(wt .. '/keep.txt'))
    call assert_match('feature-2', term_getline(buf, 1))
    " The key quits all of aVim, <Esc> cancels that.
    call term_sendkeys(buf, ' q')
    call WaitForAssert({-> assert_match('Quit aVim?', s:Screen(buf))}, 10000)
    call assert_match('All agent sessions will be closed', s:Screen(buf))
    call term_sendkeys(buf, "\<Esc>")
    call WaitForAssert({-> assert_notmatch('Quit aVim', s:Screen(buf))}, 10000)
    call assert_match('feature-2', term_getline(buf, 1))
    call term_sendkeys(buf, "\<C-\>\<C-N>:wqa\<CR>")
    call WaitForAssert({-> assert_match('Are you sure', s:Screen(buf))}, 10000)
    call term_sendkeys(buf, "\<Esc>")
    call WaitForAssert({-> assert_notmatch('Are you sure', s:Screen(buf))}, 10000)
    call assert_true(isdirectory(wt))
    call term_sendkeys(buf, "\<C-\>\<C-N>:closesession\<CR>")
    call WaitForAssert({-> assert_match('Are you sure', s:Screen(buf))}, 10000)
    call term_sendkeys(buf, 'y')
    call WaitForAssert({-> assert_false(isdirectory(wt), wt)}, 10000)
    call WaitForAssert({-> assert_true(term_getline(buf, 1) =~# 'aVim' && term_getline(buf, 1) !~# 'feature')}, 10000)
  finally
    call s:Stop(buf, repo)
  endtry
endfunc

func s:LeaveWorktree(repo)
  let wt = s:Worktree(a:repo)
  call mkdir(fnamemodify(wt, ':h'), 'p')
  call system('git -C ' .. shellescape(a:repo) .. ' worktree add -b avim/session-2 '
        \ .. shellescape(wt) .. ' HEAD')
  call writefile(['dirty'], wt .. '/dirty.txt')
  " A killed parent leaves this file behind.  Pid 1 is never a live aVim.
  call writefile(['1'], wt .. '.owner')
  return wt
endfunc

func s:BranchGone(repo, ...)
  call system('git -C ' .. shellescape(a:repo) .. ' show-ref --verify --quiet '
        \ .. shellescape('refs/heads/' .. (a:0 > 0 ? a:1 : 'avim/session-2')))
  return v:shell_error != 0
endfunc

func Test_avim_session_stale_no()
  CheckUnix
  CheckFeature terminal
  let repo = s:Repo()
  let buf = 0
  try
    let wt = s:LeaveWorktree(repo)
    call assert_true(isdirectory(wt), 'missing ' .. wt)
    let buf = s:Start(repo)
    call WaitForAssert({-> assert_match('Restore them', s:Screen(buf))}, 20000)
    call s:DeleteStale(buf)
    call WaitForAssert({-> assert_true(!isdirectory(wt) && s:BranchGone(repo))}, 10000)
    call assert_match('aVim', term_getline(buf, 1))
    call assert_notmatch('Session 2', term_getline(buf, 1))
  finally
    call s:Stop(buf, repo)
  endtry
endfunc

" An owner that is still an aVim process is left alone.
func Test_avim_session_stale_live()
  CheckUnix
  CheckFeature terminal
  CheckLinux
  let repo = s:Repo()
  let buf = 0
  try
    let wt = s:LeaveWorktree(repo)
    call writefile([string(getpid())], wt .. '.owner')
    let buf = s:Start(repo)
    call WaitForAssert({-> assert_match('aVim', term_getline(buf, 1))}, 20000)
    let t = reltime()
    while reltimefloat(reltime(t)) < 2.5
      if s:Screen(buf) =~# 'Restore them'
        call assert_report('live session was offered')
        break
      endif
      sleep 100m
    endwhile
    call assert_true(isdirectory(wt))
    call assert_true(filereadable(wt .. '.owner'))
  finally
    call s:Stop(buf, repo)
  endtry
endfunc

func Test_avim_session_stale_yes()
  CheckUnix
  CheckFeature terminal
  let repo = s:Repo()
  let buf = 0
  try
    let wt = s:LeaveWorktree(repo)
    call writefile(['only here'], wt .. '/dirty.txt')
    let buf = s:Start(repo)
    call WaitForAssert({-> assert_match('Restore them', s:Screen(buf))}, 20000)
    call term_sendkeys(buf, 'y')
    call WaitForAssert({-> assert_notmatch('Restore them', s:Screen(buf))}, 10000)
    call assert_true(filereadable(wt .. '/dirty.txt'))
    let st = system('git -C ' .. shellescape(wt) .. ' status --porcelain')
    call assert_match('dirty.txt', st)
    let home = system('git -C ' .. shellescape(repo) .. ' status --porcelain')
    call assert_notmatch('dirty.txt', home)
    call term_sendkeys(buf, "\<C-\>\<C-N>\<Space>w")
    call WaitForAssert({-> assert_match('Session 2', s:Screen(buf))}, 10000)
  finally
    call s:Stop(buf, repo)
  endtry
endfunc

" The parent answers the first HELLO with the table.  Its memory was not
" cleared, so the first table was empty (an uninitialized read, seen with
" ASan) and the dialog said "No sessions" until another session changed.
func Test_avim_session_first_table()
  CheckUnix
  CheckFeature terminal
  let repo = s:Repo()
  let buf = 0
  try
    let buf = s:Start(repo)
    call WaitForAssert({-> assert_match('aVim', term_getline(buf, 1))}, 20000)
    call term_sendkeys(buf, "\<C-\>\<C-N>\<Space>w")
    call WaitForAssert({-> assert_match('Session Explorer', s:Screen(buf))}, 10000)
    call WaitForAssert({-> assert_match('\* Session 1', s:Screen(buf))}, 10000)
    call assert_notmatch('No sessions', s:Screen(buf))
  finally
    call s:Stop(buf, repo)
  endtry
endfunc

" Started in a subdirectory, the new worktree is still beside the repository,
" never inside it.  git prints its directory relative to the subdirectory.
func Test_avim_session_subdir()
  CheckUnix
  CheckFeature terminal
  let repo = s:Repo()
  let buf = 0
  try
    call mkdir(repo .. '/sub/deep', 'p')
    let buf = s:Start(repo, repo .. '/sub/deep')
    call WaitForAssert({-> assert_match('aVim', term_getline(buf, 1))}, 20000)
    call term_sendkeys(buf, "\<C-\>\<C-N>:newsession feature-2\<CR>")
    call WaitForAssert({-> assert_match('feature-2', term_getline(buf, 1))}, 20000)
    let wt = s:Worktree(repo)
    call assert_true(isdirectory(wt), 'missing ' .. wt)
    call assert_equal([], glob(repo .. '/**/*.sessions', 0, 1))
    call assert_notmatch('sessions', system('git -C ' .. shellescape(repo)
          \ .. ' status --porcelain'))
  finally
    call s:Stop(buf, repo)
  endtry
endfunc

" Another aVim in the same repository may hold the next number.  The new
" session takes a free one.
func Test_avim_session_number_taken()
  CheckUnix
  CheckFeature terminal
  let repo = s:Repo()
  let buf = 0
  try
    let wt = s:Worktree(repo)
    let buf = s:Start(repo)
    call WaitForAssert({-> assert_match('aVim', term_getline(buf, 1))}, 20000)
    " After the start, which would offer a leftover directory as stale.
    call mkdir(wt, 'p')
    call term_sendkeys(buf, "\<C-\>\<C-N>:newsession feature-3\<CR>")
    call WaitForAssert({-> assert_match('feature-3', term_getline(buf, 1))}, 20000)
    call assert_true(isdirectory(fnamemodify(wt, ':h') .. '/session-3'))
    call assert_equal([], readdir(wt))
  finally
    call s:Stop(buf, repo)
  endtry
endfunc

" The parent exits with what Session 1 exited with.  A program that starts
" aVim as its editor, "git commit" for one, gives up on ":cq".
func Test_avim_session_exit_status()
  CheckUnix
  CheckFeature terminal
  let repo = s:Repo()
  let buf = 0
  try
    let buf = s:Start(repo)
    call WaitForAssert({-> assert_match('aVim', term_getline(buf, 1))}, 20000)
    call term_sendkeys(buf, "\<C-\>\<C-N>:3cquit\<CR>")
    call WaitForAssert({-> assert_match('finished', term_getstatus(buf))}, 10000)
    call assert_equal(3, job_info(term_getjob(buf)).exitval)
  finally
    call s:Stop(buf, repo)
  endtry
endfunc

" ":updatefromsource" in a session: the parent runs the command in the terminal
" once the editor is gone.  The command is several lines, with a backslash.
func Test_avim_session_exec()
  CheckUnix
  CheckFeature terminal
  let repo = s:Repo()
  let out = repo .. '.exec-out'
  let buf = 0
  try
    let buf = s:Start(repo)
    call WaitForAssert({-> assert_match('aVim', term_getline(buf, 1))}, 20000)
    " What is typed is a double-quoted string: four backslashes make two, and the
    " shell prints one.  \n is a newline.
    let typed = 'echo one\\\\two > ' .. out .. '\n' .. 'echo two >> ' .. out .. '; exit 5'
    call term_sendkeys(buf, "\<C-\>\<C-N>:call avim#session#Exec(\"" .. typed .. "\")\<CR>")
    " Nothing runs while the editor is there.
    sleep 300m
    call assert_false(filereadable(out))
    call term_sendkeys(buf, ":qall!\<CR>")
    call WaitForAssert({-> assert_match('finished', term_getstatus(buf))}, 10000)
    call assert_equal(['one\two', 'two'], readfile(out))
    call assert_equal(5, job_info(term_getjob(buf)).exitval)
  finally
    call s:Stop(buf, repo)
    call delete(out)
  endtry
endfunc

" Killing the attached session leaves its sibling alive and listed.
func Test_avim_session_crash()
  CheckLinux
  CheckFeature terminal
  let repo = s:Repo()
  let buf = 0
  try
    let buf = s:Start(repo)
    call WaitForAssert({-> assert_match('aVim', term_getline(buf, 1))}, 20000)
    call term_sendkeys(buf, "\<C-\>\<C-N>:newsession feature-2\<CR>")
    call WaitForAssert({-> assert_match('feature-2', term_getline(buf, 1))}, 20000)
    let wt = s:Worktree(repo)
    call writefile(['still here'], wt .. '/keep.txt')
    call assert_true(filereadable(wt .. '.owner'))
    let parent = s:Parent(buf)
    if parent <= 1
      call assert_report('no parent ' .. term_getstatus(buf) .. ' ' .. term_getline(buf, 1))
      return
    endif
    let kids = s:Kids(parent)
    let victim = 0
    let sibling = 0
    let where = []
    for pid in kids
      let cwd = ''
      try
        let cwd = resolve('/proc/' .. pid .. '/cwd')
      catch
        let cwd = 'unreadable'
      endtry
      call add(where, pid .. '=' .. cwd)
      if cwd =~# 'session-2$'
        let victim = pid
      elseif sibling == 0
        let sibling = pid
      endif
    endfor
    if len(kids) < 2 || victim <= 1 || sibling <= 1
      call assert_report('parent=' .. parent .. ' kids=' .. string(s:kid_dump)
            \ .. ' where=' .. string(where) .. ' line=' .. term_getline(buf, 1))
      return
    endif
    " The compositor called setsid(), so its pid is the process group.
    call system(['kill', '-KILL', '-' .. victim])
    call WaitForAssert({-> assert_notmatch('feature-2', term_getline(buf, 1))}, 10000)
    call assert_match('aVim', term_getline(buf, 1))
    call assert_true(filereadable(wt .. '/keep.txt'))
    call assert_false(filereadable(wt .. '.owner'))
    call assert_false(s:BranchGone(repo, 'feature-2'))
    call assert_equal(sibling, str2nr(system('ps -p ' .. sibling .. ' -o pid=')))
    call term_sendkeys(buf, "\<C-\>\<C-N>\<Space>w")
    call WaitForAssert({-> assert_match('Session Explorer', s:Screen(buf))}, 10000)
    call WaitForAssert({-> assert_match('Session 1', s:Screen(buf))}, 10000)
    call assert_notmatch('feature-2', s:Screen(buf))
    call term_sendkeys(buf, "\<CR>")
    call WaitForAssert({-> assert_match('aVim', term_getline(buf, 1))}, 5000)
    call assert_notmatch('feature-2', term_getline(buf, 1))
  finally
    call s:Stop(buf, repo)
  endtry
endfunc

" vim: shiftwidth=2 sts=2 expandtab

" --- quitting all sessions and restoring them ------------------------------

"" A fake "claude" that records how it was started.
func s:FakeClaude()
  let bin = tempname()
  call mkdir(bin, 'p')
  call writefile(['#!/bin/sh',
        \ 'echo "${PWD##*/} $*" >> ' .. shellescape(bin .. '/log'),
        \ 'exec sleep 9999'], bin .. '/claude')
  call setfperm(bin .. '/claude', 'rwxr-xr-x')
  return bin
endfunc

func s:StartClaude(repo, bin)
  let $VIMRUNTIME = fnamemodify($VIMRUNTIME, ':p')
  return term_start([fnamemodify(GetVimProg(), ':p'), '-u', 'NORC', '-N', '-U', 'NONE', '-i', 'NONE',
        \ '--cmd', 'set t_u7=',
        \ '--cmd', 'let g:avim_harness = "claude"'], #{
        \ cwd: a:repo,
        \ env: #{PATH: a:bin .. ':' .. $PATH},
        \ term_rows: 24,
        \ term_cols: 100,
        \ })
endfunc

func s:Ex(buf, cmd)
  call term_sendkeys(a:buf, "\<C-\>\<C-N>:" .. a:cmd .. "\<CR>")
endfunc

" Wait for "pat" to be on the screen.
func s:See(buf, pat)
  call WaitForAssert({-> assert_match(a:pat, s:Screen(a:buf))}, 20000)
endfunc

func s:NewSession(buf, name)
  call s:Ex(a:buf, 'newsession ' .. a:name)
  call WaitForAssert({-> assert_match('aVim  ' .. a:name, term_getline(a:buf, 1))}, 20000)
  call s:See(a:buf, 'Input Mode\|Standard Mode')
endfunc

" Back to Session 1 from the session after it.
func s:ToFirst(buf)
  call term_sendkeys(a:buf, "\<C-\>\<C-N>[w")
  call WaitForAssert({-> assert_match('^ aVim\s*$', term_getline(a:buf, 1))}, 10000)
endfunc

func s:Finished(buf)
  call WaitForAssert({-> assert_match('finished', term_getstatus(a:buf))}, 20000)
endfunc

func s:Cleanup(buf, repo)
  if a:buf > 0 && bufexists(a:buf)
    let parent = s:Parent(a:buf)
    if parent > 1 && term_getstatus(a:buf) !~# 'finished'
      call system('kill -KILL ' .. parent)
      call WaitFor({-> term_getstatus(a:buf) =~# 'finished'}, 5000)
    endif
    exe a:buf .. 'bwipe!'
  endif
  call delete(fnamemodify(s:Worktree(a:repo), ':h'), 'rf')
  call delete(a:repo, 'rf')
endfunc

" Keeping the sessions saves what each had open, and restoring brings back the
"" files and the cursor, with the choice of a harness shown.
func Test_avim_session_quit_keep_restore()
  CheckUnix
  CheckFeature terminal
  let repo = s:Repo()
  let bin = s:FakeClaude()
  let wt = s:Worktree(repo)
  let buf = 0
  try
    let buf = s:StartClaude(repo, bin)
    call s:See(buf, 'aVim')
    call WaitForAssert({-> assert_true(filereadable(bin .. '/log'))}, 20000)
    call s:NewSession(buf, 'keepme')
    call s:Ex(buf, 'edit a.txt')
    call s:See(buf, '1 one')
    call term_sendkeys(buf, "Atwo\<CR>three\<Esc>")
    call s:Ex(buf, 'write')
    call WaitForAssert({-> assert_equal(['onetwo', 'three'], readfile(wt .. '/a.txt'))}, 10000)
    call s:ToFirst(buf)

    " <Space>q asks, the first key is not taken as a mapping
    call term_sendkeys(buf, ' q')
    call s:See(buf, '\[x\] Keep sessions and worktrees')
    call term_sendkeys(buf, "\<Tab>\<CR>")
    call WaitForAssert({-> assert_notmatch('Quit aVim', s:Screen(buf))}, 10000)
    call assert_match('running', term_getstatus(buf))

    call term_sendkeys(buf, ' q')
    call s:See(buf, 'Quit aVim?')
    call term_sendkeys(buf, "\<CR>")
    call s:Finished(buf)
    call s:See(buf, 'kept the worktree of keepme')
    call assert_true(isdirectory(wt))
    call assert_false(filereadable(wt .. '.owner'))
    let state = json_decode(join(readfile(wt .. '.state')))
    call assert_equal([#{path: 'a.txt', line: 2, col: 5}], state.tabs)
    exe buf .. 'bwipe!'

    call writefile([], bin .. '/log')
    let buf = s:StartClaude(repo, bin)
    call s:See(buf, 'Restore them')
    call term_sendkeys(buf, "\<CR>")
    call WaitForAssert({-> assert_notmatch('Restore them', s:Screen(buf))}, 10000)
    call term_sendkeys(buf, "\<C-\>\<C-N>\<Space>w")
    call s:See(buf, 'Session Explorer\_.*  keepme ')
    call term_sendkeys(buf, "j\<CR>")
    call WaitForAssert({-> assert_match('aVim  keepme', term_getline(buf, 1))}, 10000)

    " the choice of a harness is shown, although one is set, and none is started
    call s:See(buf, 'Choose the agent harness')
    call s:See(buf, 'Agent  a.txt')
    call assert_equal([], filter(readfile(bin .. '/log'), 'v:val =~# "^session-2"'))
    call assert_equal([], filter(readfile(bin .. '/log'), 'v:val =~# "continue"'))

    " the file is a tab, with the cursor where it was
    call term_sendkeys(buf, " m\<S-Tab>")
    call s:See(buf, '1 onetwo')
    call term_sendkeys(buf, "rX")
    call s:See(buf, '2 threX')
  finally
    call s:Cleanup(buf, repo)
    call delete(bin, 'rf')
  endtry
endfunc

" Quitting all sessions tells about the comments of each that were not sent.
func Test_avim_session_quit_comments()
  CheckFeature terminal
  let repo = s:Repo()
  let buf = 0
  try
    let buf = s:Start(repo)
    call s:See(buf, 'aVim')
    call s:NewSession(buf, 'review')
    " none: Quit has the focus, not tried here
    call term_sendkeys(buf, ' q')
    call s:See(buf, 'Quit aVim?')
    call assert_notmatch('comment', s:Screen(buf))
    call term_sendkeys(buf, "\<Esc>")
    call WaitForAssert({-> assert_notmatch('Quit aVim', s:Screen(buf))}, 10000)

    " with a file that is not written, which is asked about first
    call s:Ex(buf, 'edit a.txt')
    call s:See(buf, '1 one')
    call term_sendkeys(buf, " r")
    call s:See(buf, 'Comment on a.txt:1')
    call term_sendkeys(buf, "text\t\r")
    call WaitForAssert({-> assert_notmatch('Comment on', s:Screen(buf))}, 10000)
    call term_sendkeys(buf, "Amine\<Esc>")
    call s:See(buf, '1 onemine')
    call s:ToFirst(buf)
    call term_sendkeys(buf, ' q')
    call s:See(buf, 'Unsaved changes\_.*a.txt')
    call term_sendkeys(buf, "\<CR>")
    call s:See(buf, 'Quit aVim?')
    call s:See(buf, '1 review comment for the agent is not sent')
    call s:See(buf, 'will be lost. In: review\.')
    call assert_equal(['onemine'], readfile(s:Worktree(repo) .. '/a.txt'))

    " Cancel has the focus
    call term_sendkeys(buf, "\<CR>")
    call WaitForAssert({-> assert_notmatch('Quit aVim', s:Screen(buf))}, 10000)
    call assert_match('running', term_getstatus(buf))
    call term_sendkeys(buf, ' q')
    call s:See(buf, 'In: review\.')
    call term_sendkeys(buf, "\<S-Tab>\<CR>")
    call s:Finished(buf)
  finally
    call s:Cleanup(buf, repo)
  endtry
endfunc

" Deleting shows what is lost, also after writing the files of another
" session, and a bare <CR> on the last question deletes nothing.
func Test_avim_session_quit_delete()
  CheckUnix
  CheckFeature terminal
  let repo = s:Repo()
  let wt = s:Worktree(repo)
  let buf = 0
  try
    let buf = s:Start(repo)
    call s:See(buf, 'aVim')
    call s:NewSession(buf, 'doomed')
    call system('git -C ' .. shellescape(wt)
          \ .. ' -c user.name=t -c user.email=t@t commit -q --allow-empty -m mine')
    call s:Ex(buf, 'edit a.txt')
    call s:See(buf, '1 one')
    call term_sendkeys(buf, "Aunsaved\<Esc>")
    call s:ToFirst(buf)

    call term_sendkeys(buf, ' q')
    call s:See(buf, 'Unsaved changes')
    call s:See(buf, 'a.txt')
    call term_sendkeys(buf, "\<CR>")
    call s:See(buf, 'Quit aVim?')
    call assert_equal(['oneunsaved'], readfile(wt .. '/a.txt'))

    " uncheck, then Quit
    call term_sendkeys(buf, "\<S-Tab> ")
    call s:See(buf, '1 uncommitted file')
    call s:See(buf, '1 commit on no other branch')
    call term_sendkeys(buf, "\<Tab>\<CR>")
    call s:See(buf, 'Delete this work?')
    call term_sendkeys(buf, "\<CR>")
    call WaitForAssert({-> assert_notmatch('Delete this work', s:Screen(buf))}, 10000)
    call assert_true(isdirectory(wt))
    call assert_false(s:BranchGone(repo, 'doomed'))

    " the same again, and this time Delete
    call term_sendkeys(buf, ' q')
    call s:See(buf, 'Quit aVim?')
    call term_sendkeys(buf, "\<S-Tab> ")
    call term_sendkeys(buf, "\<Tab>\<CR>")
    call s:See(buf, 'Delete this work?')
    call term_sendkeys(buf, "\<S-Tab>\<CR>")
    call s:Finished(buf)
    call assert_false(isdirectory(wt))
    call assert_true(s:BranchGone(repo, 'doomed'))
    call assert_false(isdirectory(fnamemodify(wt, ':h')))
  finally
    call s:Cleanup(buf, repo)
  endtry
endfunc

" Work that appears while the dialog is up is shown before anything is
" deleted.  A worktree that cannot be removed is kept and reported.
func Test_avim_session_quit_delete_changed_and_locked()
  CheckUnix
  CheckFeature terminal
  let repo = s:Repo()
  let wt = s:Worktree(repo)
  let buf = 0
  try
    let buf = s:Start(repo)
    call s:See(buf, 'aVim')
    call s:NewSession(buf, 'late')
    call s:ToFirst(buf)
    call term_sendkeys(buf, ' q')
    call s:See(buf, 'Quit aVim?')
    call term_sendkeys(buf, "\<S-Tab> ")
    call s:See(buf, 'nothing to lose')
    call writefile(['new'], wt .. '/new.txt')
    call system('git -C ' .. shellescape(repo) .. ' worktree lock ' .. shellescape(wt))
    call term_sendkeys(buf, "\<Tab>\<CR>")
    call s:See(buf, 'Something changed since you were asked')
    call s:See(buf, '1 uncommitted file')
    call assert_true(isdirectory(wt))
    " it starts on Cancel now, "Quit" is one to the left
    call term_sendkeys(buf, "\<S-Tab>\<CR>")
    call s:See(buf, 'Delete this work?')
    call term_sendkeys(buf, "\<S-Tab>\<CR>")
    call s:Finished(buf)
    call s:See(buf, 'could not remove')
    call assert_true(filereadable(wt .. '/new.txt'))
    call assert_false(s:BranchGone(repo, 'late'))
    call assert_false(filereadable(wt .. '.removing'))
  finally
    call system('git -C ' .. shellescape(repo) .. ' worktree unlock ' .. shellescape(wt))
    call s:Cleanup(buf, repo)
  endtry
endfunc

" A session that does not answer keeps its worktree.
func Test_avim_session_quit_frozen()
  CheckLinux
  CheckFeature terminal
  let repo = s:Repo()
  let wt = s:Worktree(repo)
  let buf = 0
  let editor = 0
  try
    let buf = s:Start(repo)
    call s:See(buf, 'aVim')
    call s:NewSession(buf, 'frozen')
    call s:ToFirst(buf)
    for stpath in glob('/proc/[0-9]*/cmdline', 0, 1)
      let pid = str2nr(matchstr(stpath, '/proc/\zs\d\+'))
      if resolve('/proc/' .. pid .. '/cwd') ==# resolve(wt)
            \ && s:Cmdline(pid) =~# '--avim-session'
        let editor = pid
      endif
    endfor
    call assert_true(editor > 1)
    call system('kill -STOP ' .. editor)
    call term_sendkeys(buf, ' q')
    call s:See(buf, 'Not responding: frozen')
    call term_sendkeys(buf, "\<S-Tab> ")
    call s:See(buf, 'not responding, it is kept')
    call term_sendkeys(buf, "\<Tab>\<CR>")
    call s:Finished(buf)
    call assert_true(isdirectory(wt))
    call assert_false(s:BranchGone(repo, 'frozen'))
  finally
    if editor > 1
      call system('kill -KILL ' .. editor)
    endif
    call s:Cleanup(buf, repo)
  endtry
endfunc

" Two aVims that start together restore a session once.
func Test_avim_session_restore_once()
  CheckUnix
  CheckFeature terminal
  let repo = s:Repo()
  let buf = 0
  let other = 0
  try
    call s:LeaveWorktree(repo)
    let buf = s:Start(repo)
    let other = s:Start(repo)
    call s:See(buf, 'Restore them')
    call s:See(other, 'Restore them')
    call term_sendkeys(buf, "\<CR>")
    call WaitForAssert({-> assert_true(readfile(s:Worktree(repo) .. '.owner')[0] != '1')}, 10000)
    call term_sendkeys(other, "\<CR>")
    call s:See(other, 'is open in another aVim')
  finally
    if other > 0
      call job_stop(term_getjob(other), 'kill')
      call WaitFor({-> term_getstatus(other) =~# 'finished'}, 5000)
      exe other .. 'bwipe!'
    endif
    call s:Cleanup(buf, repo)
  endtry
endfunc

" Text that was not written when aVim was killed comes back.
func Test_avim_session_restore_swap()
  CheckUnix
  CheckFeature terminal
  let repo = s:Repo()
  let wt = s:Worktree(repo)
  let buf = 0
  try
    let buf = s:Start(repo)
    call s:See(buf, 'aVim')
    call s:NewSession(buf, 'killed')
    call s:Ex(buf, 'edit a.txt')
    call s:See(buf, '1 one')
    call term_sendkeys(buf, "Alost\<Esc>")
    call s:See(buf, 'onelost')
    call s:Ex(buf, 'preserve')
    call WaitForAssert({-> assert_true(filereadable(wt .. '.state')
          \ && join(readfile(wt .. '.state')) =~# 'a.txt')}, 10000)
    call system('kill -KILL ' .. s:Parent(buf))
    call s:Finished(buf)
    exe buf .. 'bwipe!'
    call assert_equal(['one'], readfile(wt .. '/a.txt'))

    let buf = s:Start(repo)
    call s:See(buf, 'Restore them')
    call term_sendkeys(buf, "\<CR>")
    call WaitForAssert({-> assert_notmatch('Restore them', s:Screen(buf))}, 10000)
    call term_sendkeys(buf, "\<C-\>\<C-N>\<Space>w")
    " the row of the list, once the session is there
    call s:See(buf, 'Session Explorer\_.*  killed ')
    call term_sendkeys(buf, "j\<CR>")
    call WaitForAssert({-> assert_match('aVim  killed', term_getline(buf, 1))}, 10000)
    call s:See(buf, 'Choose the agent harness')
    call term_sendkeys(buf, " m\<S-Tab>")
    call s:See(buf, '1 onelost')
    call s:Ex(buf, 'write')
    call WaitForAssert({-> assert_equal(['onelost'], readfile(wt .. '/a.txt'))}, 10000)
  finally
    call s:Cleanup(buf, repo)
  endtry
endfunc

" The row under the cursor of the Session Explorer has the color of its session.
func Test_avim_session_explorer_row_color()
  CheckFeature terminal
  let repo = s:Repo()
  let buf = 0
  try
    let buf = s:Start(repo)
    call WaitForAssert({-> assert_match('aVim', term_getline(buf, 1))}, 20000)
    " the ribbon of a session has its color
    let colors = [s:Bg(buf, [1, 2])]
    call s:NewSession(buf, 'tinted')
    call add(colors, s:Bg(buf, [1, 2]))
    call assert_notequal(colors[0], colors[1])

    " from the second session, its own row first, then Session 1
    call term_sendkeys(buf, "\<C-\>\<C-N> w")
    call WaitForAssert({-> assert_match('Session Explorer', s:Screen(buf))}, 10000)
    for [key, row, color] in [['', 'tinted', colors[1]],
          \ ['k', 'Session 1', colors[0]], ['j', 'tinted', colors[1]]]
      call term_sendkeys(buf, key)
      " from the name to the end of the line, without another color in it
      call WaitForAssert({-> assert_equal(color,
            \ s:Bg(buf, s:Find(buf, row)), row)}, 10000)
      let [line, col] = s:Find(buf, row)
      call assert_equal(repeat([color], 24),
            \ map(range(col, col + 23), {_, c -> s:Bg(buf, [line, c])}), row)
      call assert_equal(repeat([s:Fg(buf, [line, col])], 24),
            \ map(range(col, col + 23), {_, c -> s:Fg(buf, [line, c])}), row)
      call assert_notmatch("\u2588", s:Screen(buf))
    endfor
  finally
    call s:Stop(buf, repo)
  endtry
endfunc
