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

func Test_avim_session_dialog()
  if &columns < 40 || &lines < 16
    throw 'Skipped: screen too small'
  endif
  call avim#session#Reset()
  call avim#session#SetRows([
        \ "1\tSession 1\t-\t1\t/tmp/one",
        \ "2\tSession 2\t#61afef\t0\t/tmp/two",
        \ ])
  call avim#session#Open()
  call assert_true(avim#session#IsOpen())
  let text = join(getbufline(winbufnr(avim#session#Popup()), 1, '$'), "\n")
  call assert_match('Sessions', text)
  call assert_match('Session 1', text)
  call assert_match('Session 2', text)
  call feedkeys("\<Down>\<CR>", 'xt')
  call assert_false(avim#session#IsOpen())
  call assert_equal('ATTACH 2', avim#session#LastCmd())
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
    call term_sendkeys(buf, "\<C-\>\<C-N>:newsession\<CR>")
    call WaitForAssert({-> assert_match('Session 2', term_getline(buf, 1))}, 20000)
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
    call assert_false(s:BranchGone(repo))
    let again = s:Start(repo)
    call WaitForAssert({-> assert_match('Restore them', s:Screen(again))}, 20000)
    call term_sendkeys(again, 'n')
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
    call term_sendkeys(buf, "\<C-\>\<C-N>:newsession\<CR>")
    call WaitForAssert({-> assert_match('Session 2', term_getline(buf, 1))}, 20000)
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
    call assert_false(s:BranchGone(repo))
    let again = s:Start(repo)
    call WaitForAssert({-> assert_match('Restore them', s:Screen(again))}, 20000)
    call term_sendkeys(again, 'n')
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
    call term_sendkeys(buf, "\<C-\>\<C-N>:newsession\<CR>")
    call WaitForAssert({-> assert_match('Session 2', term_getline(buf, 1))}, 20000)
    let wt = s:Worktree(repo)
    call assert_true(isdirectory(wt), 'missing ' .. wt)
    call writefile(['only here'], wt .. '/only-here.txt')
    let st = system('git -C ' .. shellescape(repo) .. ' status --porcelain')
    call assert_notmatch('only-here', st)
    call term_sendkeys(buf, "\<C-\>\<C-N>:qa!\<CR>")
    call WaitForAssert({-> assert_match('Are you sure', s:Screen(buf))}, 10000)
    call term_sendkeys(buf, 'y')
    call WaitForAssert({-> assert_true(term_getline(buf, 1) =~# 'aVim' && term_getline(buf, 1) !~# 'Session')}, 10000)
    call WaitForAssert({-> assert_false(isdirectory(wt), wt)}, 10000)
    call term_sendkeys(buf, "\<C-\>\<C-N>:newsession\<CR>")
    call WaitForAssert({-> assert_match('Session 2', term_getline(buf, 1))}, 20000)
    call assert_true(isdirectory(wt), 'missing ' .. wt)
    call writefile(['still here'], wt .. '/only-here.txt')
    call term_sendkeys(buf, "\<C-\>\<C-N>:closesession\<CR>")
    call WaitForAssert({-> assert_match('Are you sure', s:Screen(buf))}, 10000)
    call term_sendkeys(buf, 'y')
    call WaitForAssert({-> assert_true(term_getline(buf, 1) =~# 'aVim' && term_getline(buf, 1) !~# 'Session')}, 10000)
    call WaitForAssert({-> assert_false(isdirectory(wt), wt)}, 10000)
  finally
    call s:Stop(buf, repo)
  endtry
endfunc

" A leftover worktree is offered at startup.  No removes it.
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
  call assert_match('Yes', text)
  call assert_match('No', text)
  call feedkeys("\<Right>\<CR>", 'xt')
  call assert_false(avim#session#StaleOpen())
  call assert_equal('DISCARD', avim#session#LastCmd())
endfunc

" Closing a later session asks before it discards the worktree.
" Enter starts on No, so it cancels.  Session 1 is not asked.
func Test_avim_session_discard_dialog()
  if &columns < 40 || &lines < 16
    throw 'Skipped: screen too small'
  endif
  let save_id = getenv('AVIM_SESSION_ID')
  let save_pid = getenv('AVIM_SESSION_PID')
  call avim#session#Reset()
  try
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
    call assert_match('Yes', text)
    call assert_match('No', text)
    call feedkeys("\<CR>", 'xt')
    call assert_false(avim#session#DiscardOpen())
    call assert_false(avim#session#ConfirmQuit('wqa'))
    call feedkeys("n", 'xt')
    call assert_false(avim#session#DiscardOpen())
    call assert_false(avim#session#ConfirmQuit('xa!'))
    call feedkeys("\<Esc>", 'xt')
    call assert_false(avim#session#DiscardOpen())
  finally
    call setenv('AVIM_SESSION_ID', save_id)
    call setenv('AVIM_SESSION_PID', save_pid)
    call avim#session#Reset()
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
    call term_sendkeys(buf, "\<C-\>\<C-N>:newsession\<CR>")
    call WaitForAssert({-> assert_match('Session 2', term_getline(buf, 1))}, 20000)
    let wt = s:Worktree(repo)
    call writefile(['keep me'], wt .. '/keep.txt')
    call term_sendkeys(buf, "\<C-\>\<C-N>:qall!\<CR>")
    call WaitForAssert({-> assert_match('Are you sure', s:Screen(buf))}, 10000)
    call term_sendkeys(buf, 'n')
    call WaitForAssert({-> assert_notmatch('Are you sure', s:Screen(buf))}, 10000)
    call assert_true(filereadable(wt .. '/keep.txt'))
    call assert_match('Session 2', term_getline(buf, 1))
    call term_sendkeys(buf, "\<C-\>\<C-N>:wqa\<CR>")
    call WaitForAssert({-> assert_match('Are you sure', s:Screen(buf))}, 10000)
    call term_sendkeys(buf, "\<Esc>")
    call WaitForAssert({-> assert_notmatch('Are you sure', s:Screen(buf))}, 10000)
    call assert_true(isdirectory(wt))
    call term_sendkeys(buf, "\<C-\>\<C-N>:closesession\<CR>")
    call WaitForAssert({-> assert_match('Are you sure', s:Screen(buf))}, 10000)
    call term_sendkeys(buf, 'y')
    call WaitForAssert({-> assert_false(isdirectory(wt), wt)}, 10000)
    call WaitForAssert({-> assert_true(term_getline(buf, 1) =~# 'aVim' && term_getline(buf, 1) !~# 'Session')}, 10000)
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

func s:BranchGone(repo)
  call system('git -C ' .. shellescape(a:repo)
        \ .. ' show-ref --verify --quiet refs/heads/avim/session-2')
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
    call term_sendkeys(buf, 'n')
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
    call WaitForAssert({-> assert_match('Sessions', s:Screen(buf))}, 10000)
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
    call term_sendkeys(buf, "\<C-\>\<C-N>:newsession\<CR>")
    call WaitForAssert({-> assert_match('Session 2', term_getline(buf, 1))}, 20000)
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
    call term_sendkeys(buf, "\<C-\>\<C-N>:newsession\<CR>")
    call WaitForAssert({-> assert_match('Session 3', term_getline(buf, 1))}, 20000)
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
    call term_sendkeys(buf, "\<C-\>\<C-N>:newsession\<CR>")
    call WaitForAssert({-> assert_match('Session 2', term_getline(buf, 1))}, 20000)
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
    call WaitForAssert({-> assert_notmatch('Session 2', term_getline(buf, 1))}, 10000)
    call assert_match('aVim', term_getline(buf, 1))
    call assert_true(filereadable(wt .. '/keep.txt'))
    call assert_false(filereadable(wt .. '.owner'))
    call assert_false(s:BranchGone(repo))
    call assert_equal(sibling, str2nr(system('ps -p ' .. sibling .. ' -o pid=')))
    call term_sendkeys(buf, "\<C-\>\<C-N>\<Space>w")
    call WaitForAssert({-> assert_match('Sessions', s:Screen(buf))}, 10000)
    call WaitForAssert({-> assert_match('Session 1', s:Screen(buf))}, 10000)
    call assert_notmatch('Session 2', s:Screen(buf))
    call term_sendkeys(buf, "\<CR>")
    call WaitForAssert({-> assert_match('aVim', term_getline(buf, 1))}, 5000)
    call assert_notmatch('Session 2', term_getline(buf, 1))
  finally
    call s:Stop(buf, repo)
  endtry
endfunc

" vim: shiftwidth=2 sts=2 expandtab
