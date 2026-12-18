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
" --avim-session argument itself stays intact.  ps command= truncates.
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
    if cmd =~# '--avim-session'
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
    " The child called setsid(), so its pid is the process group.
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
