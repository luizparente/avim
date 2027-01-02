" Tests for the aVim layout: runtime/autoload/avim.vim

scriptencoding utf-8
source util/check.vim
CheckFeature terminal
CheckFeature timers
CheckUnix
CheckExecutable git

func SetUp()
  " Load the autoload scripts now, the tests go to another directory and the
  " 'runtimepath' of the test is relative.
  call avim#Stop()
  call avim#commit#Reset()
  call avim#rename#Close()
  call avim#search#Reset()
  call avim#fsearch#Reset()
  call avim#close#Close()
  call avim#settings#Close()
  call avim#session#Ribbon()
  call avim#shadow#Redefine()
  " The same for the color script: the tests below call it after changing
  " directory.
  call avim#colors#TrueColorTerminal({})
  call avim#comment#Total()
  " The Main Panel starts a shell, without this it asks which harness to start.
  let g:avim_harness = &shell
  set timeoutlen=100
  let s:save_cwd = getcwd()
  let s:save_encoding = &encoding
endfunc

func TearDown()
  " Panels cannot be closed, unless they are no longer panels.  Needed for the
  " test runner to clean up.
  call avim#commit#Reset()
  call avim#search#Reset()
  call avim#fsearch#Reset()
  call avim#close#Close()
  call avim#settings#Close()
  call avim#comment#Reset()
  call avim#Release()
  set timeoutlen&
  exe 'cd ' .. fnameescape(s:save_cwd)
  silent! nunmap <Tab>
  silent! nunmap <S-Tab>
  silent! nunmap <Space>d
  silent! nunmap <Space>f
  silent! nunmap <Space>e
  silent! nunmap <Space>m
  silent! nunmap <Space>n
  silent! nunmap <Space>l
  silent! nunmap <Space>t
  silent! nunmap <Space>c
  for mode in ['n', 'x', 's', 'i', 't']
    execute 'silent!' mode .. 'unmap <C-`>'
    execute 'silent!' mode .. 'unmap <C-@>'
  endfor
  silent! nunmap <Space>s
  silent! nunmap <Space>o
  silent! nunmap <Space>w
  silent! nunmap <Space>x
  silent! nunmap <Space>q
  silent! nunmap <Space>p
  silent! nunmap [w
  silent! nunmap ]w
  silent! call avim#session#Reset()
  silent! call avim#colors#ResetAccent()
  silent! nunmap <C-]>
  execute "silent! nunmap \x1d"
  silent! nunmap <C-G>
  silent! tunmap <C-G>
  silent! tunmap <F9>
  unlet! g:avim_commit_key g:avim_leave_key
  silent! autocmd! avim
  unlet! g:avim_disable g:avim_icons g:avim_harness g:avim_explorer g:avim_terminal
  set fillchars& laststatus& showtabline& tabline&
endfunc

" Make a git repository with one commit in a new directory, make it the
" current directory and return the directory name.
func s:MakeRepo()
  let dir = tempname()
  call mkdir(dir .. '/sub', 'p')
  exe 'cd ' .. fnameescape(dir)
  call system('git init -q')
  call writefile(['one', 'two'], 'a.txt')
  call writefile(['bee'], 'sub/b.txt')
  call system('git add .')
  call system('git -c user.name=test -c user.email=test@example.com commit -q -m init')
  return dir
endfunc

" Return the window IDs of the panels, found from the window layout.
func s:Panels()
  let layout = winlayout()
  call assert_equal('row', layout[0])
  call assert_equal('leaf', layout[1][0][0])
  call assert_equal('col', layout[1][1][0])
  " The Main Panel has a line with tabs above it.
  call assert_equal(3, len(layout[1][1][1]))
  let panels = {'diff': layout[1][0][1]}
  let panels.tabs = layout[1][1][1][0][1]
  let panels.main = layout[1][1][1][1][1]
  let panels.term = layout[1][1][1][2][1]
  return panels
endfunc

func s:DiffLines()
  return getbufline(winbufnr(s:Panels().diff), 1, '$')
endfunc

" The lines of the left panel as text: the Nerd Font icons are a triangle that
" points right for a closed directory, down for an open one, and a dot for a
" file.  Without the counts of directories and without trailing spaces.
func s:Tree()
  return map(getbufline(winbufnr(s:Panels().diff), 1, '$'), {_, l ->
        \ substitute(l, "\uf07b", '▸', 'g')->substitute("\uf07c", '▾', 'g')
        \ ->substitute("\uf15c", '·', 'g')
        \ ->substitute('\(▸\|▾\) \(.\{-1,}\) \+\d\+ *$', '\1 \2', '')
        \ ->substitute(' \+[+-]\d\+ -\d\+ *$', '', '')
        \ ->substitute(' \+$', '', '')})
endfunc

" The types of the text properties of a line, not the one of the lit line.
func s:Types(buf, lnum)
  return filter(map(prop_list(a:lnum, {'bufnr': a:buf}), {_, p -> p.type}),
        \ {_, t -> t !~ '^AvimSelected'})
endfunc

func s:Panel()
  return getwinvar(0, 'avim_panel', '')
endfunc

" Standard Mode hides the cursor.  Select Mode and the command line show it.
func Test_avim_standard_mode_hides_cursor()
  let save_ve = &t_ve
  try
    let &t_ve = 'AVIM-CURSOR'
    call avim#Setup()
    " The Agent starts in Terminal-Job, which is Input Mode.  The Diff
    " Explorer is Standard Mode, and its buffer is not modifiable.
    call win_gotoid(s:Panels().diff)
    call assert_equal('n', mode())
    call assert_equal('', &t_ve)
    call feedkeys('v', 'xt')
    call assert_equal('AVIM-CURSOR', &t_ve)
    call feedkeys("\<Esc>", 'xt')
    call assert_equal('', &t_ve)
    " feedkeys(':', 'xt') does not stay on the command line.  Record 't_ve'
    " while it is open, then leave it.
    let g:avim_cmdline_ve = 'unset'
    augroup avim_cursor_test
      autocmd!
      autocmd CmdlineEnter * let g:avim_cmdline_ve = &t_ve
    augroup END
    call feedkeys(":\<Esc>", 'xt')
    call assert_equal('AVIM-CURSOR', g:avim_cmdline_ve)
    call WaitForAssert({-> assert_equal('', &t_ve)})
    call avim#Release()
    call assert_equal('AVIM-CURSOR', &t_ve)
  finally
    autocmd! avim_cursor_test
    augroup! avim_cursor_test
    unlet! g:avim_cmdline_ve
    silent! call avim#Release()
    let &t_ve = save_ve
    call feedkeys("\<Esc>", 'xt')
  endtry
endfunc

" A file shows the cursor in Standard Mode, the panels do not.
func Test_avim_file_shows_cursor()
  let repo = s:MakeRepo()
  let save_ve = &t_ve
  try
    let &t_ve = 'AVIM-CURSOR'
    call avim#Setup()
    let panels = s:Panels()
    call win_gotoid(panels.diff)
    call assert_equal('', &t_ve)

    call avim#OpenFile(repo .. '/a.txt')
    call assert_equal(['main', 'n', ''], [s:Panel(), mode(), &buftype])
    call assert_equal('AVIM-CURSOR', &t_ve)
    " It stays when a mode or the command line ends.
    call feedkeys("v\<Esc>:\<Esc>", 'xt')
    call assert_equal('AVIM-CURSOR', &t_ve)

    " A dialog hides it and puts it back.
    call avim#search#Open()
    call assert_equal('', &t_ve)
    call avim#search#Close()
    call assert_equal('AVIM-CURSOR', &t_ve)

    " The panels still hide it, back in the file it is there again.
    call win_gotoid(panels.diff)
    call assert_equal('', &t_ve)
    call avim#Goto('main')
    call assert_equal('AVIM-CURSOR', &t_ve)

    " Hiding and showing the terminal goes through other windows.
    call avim#HideTerminal()
    call assert_equal(['main', 'AVIM-CURSOR'], [s:Panel(), &t_ve])
    call avim#ShowTerminal()
    call assert_equal(['main', 'AVIM-CURSOR'], [s:Panel(), &t_ve])
    call avim#Goto('term')
    call assert_equal('term', s:Panel())
    " Arriving in a terminal is a key that waits to be processed.
    call feedkeys('', 'xt')
    call WaitForAssert({-> assert_match('normal', term_getstatus(bufnr()))})
    call assert_equal('', &t_ve)
  finally
    silent! call avim#search#Close()
    silent! call avim#Release()
    let &t_ve = save_ve
  endtry
endfunc

func Test_avim_layout()
  call avim#Setup()
  let panels = s:Panels()

  call assert_equal('nofile', getbufvar(winbufnr(panels.diff), '&buftype'))
  call assert_equal('nofile', getbufvar(winbufnr(panels.tabs), '&buftype'))
  call assert_equal(1, winheight(panels.tabs))
  call assert_equal('terminal', getbufvar(winbufnr(panels.main), '&buftype'))
  call assert_equal('terminal', getbufvar(winbufnr(panels.term), '&buftype'))
  for name in keys(panels)
    call assert_equal(name, getwinvar(panels[name], 'avim_panel'))
  endfor

  " The Diff Explorer is on the left, over the full height.
  let [diffrow, diffcol] = win_screenpos(panels.diff)
  let [tabsrow, tabscol] = win_screenpos(panels.tabs)
  let [mainrow, maincol] = win_screenpos(panels.main)
  let [termrow, termcol] = win_screenpos(panels.term)
  " row 1 is the ribbon
  call assert_equal(2, diffrow)
  call assert_equal(1, diffcol)
  call assert_equal(diffrow, tabsrow)
  " the tabs, then the line below them
  call assert_equal(tabsrow + 2, mainrow)
  call assert_equal(maincol, tabscol)
  call assert_true(maincol > diffcol)
  call assert_equal(maincol, termcol)
  call assert_true(termrow > mainrow)
  call assert_true(winheight(panels.term) < winheight(panels.main))

  " The cursor starts in the Main Panel.
  call assert_equal(panels.main, win_getid())
endfunc

" setbufvar() of an option on a buffer that is not in a window inserts the
" autocmd window and removes it again.  The panels stay open, so exit cannot
" collapse to one window before it frees that autocmd window.  A
" heap-use-after-free on that free is only reported by ASan or valgrind.
func Test_avim_hidden_buf_option_at_exit()
  call avim#Setup()
  badd Xhidden-avim.txt
  call setbufvar(bufnr('Xhidden-avim.txt'), '&modifiable', 0)
  call assert_equal(0, getbufvar(bufnr('Xhidden-avim.txt'), '&modifiable'))
  call assert_true(winnr('$') > 1)
endfunc

func Test_avim_tab_cycles_panels()
  call avim#Setup()
  let panels = s:Panels()
  call win_gotoid(panels.diff)
  let seen = []
  for i in range(6)
    call feedkeys("\<Tab>", 'xt')
    call add(seen, s:Panel())
  endfor
  call assert_equal(['main', 'term', 'diff', 'main', 'term', 'diff'], seen)
endfunc

func Test_avim_space_mappings()
  call avim#Setup()
  let panels = s:Panels()
  call win_gotoid(panels.diff)

  call feedkeys(" m", 'xt')
  call assert_equal(panels.main, win_getid())
  call feedkeys(" d", 'xt')
  call assert_equal(panels.diff, win_getid())
  " also when going to the panel we are in
  call feedkeys(" d", 'xt')
  call assert_equal(panels.diff, win_getid())

  " <Space>t hides the Built-In Terminal and shows it again.
  call feedkeys(" t", 'xt')
  call assert_equal(panels.diff, win_getid())
  call assert_equal(2, len(winlayout()[1][1][1]))
  call feedkeys(" t", 'xt')
  call assert_equal(panels.diff, win_getid())
  call assert_equal(3, len(winlayout()[1][1][1]))
endfunc

" CTRL-] leaves a job.  Pressed again in Standard Mode it is not a tag jump
" that fails: that ends in a prompt, which takes the next <Space>.
func Test_avim_leave_key_in_standard_mode()
  call s:MakeRepo()
  call writefile(['word'], 'Xavim-word.txt')
  call avim#Setup()
  let panels = s:Panels()

  for panel in ['diff', 'main', 'term']
    call avim#Goto(panel)
    call feedkeys('', 'xt')
    let v:errmsg = ''
    call feedkeys("\<C-]>", 'xt')
    call assert_equal('', v:errmsg, panel)
  endfor
  call avim#GotoView('files')
  call search('a\.txt')
  let v:errmsg = ''
  call feedkeys("\<C-]>", 'xt')
  call assert_equal('', v:errmsg)

  " with tags there is something to jump to, the key is Vim's
  call writefile(["zzz\ta.txt\t1"], 'tags')
  call assert_fails('call feedkeys("\<C-]>", "xt")', 'E426:')
  call delete('tags')

  " and so it is in a file
  call avim#OpenFile('Xavim-word.txt')
  call assert_fails('call feedkeys("\<C-]>", "xt")', 'E433:')
endfunc

" A CTRL-] mapping of the user stays.
func Test_avim_leave_key_user_mapping()
  call s:MakeRepo()
  nnoremap <C-]> <Cmd>let g:avim_mine = 1<CR>
  call avim#Setup()
  call avim#GotoView('files')
  call feedkeys("\<C-]>", 'xt')
  call assert_equal(1, get(g:, 'avim_mine', 0))
  unlet! g:avim_mine
endfunc

" Showing and hiding the Built-In Terminal leaves the cursor where it is.
func Test_avim_terminal_toggle_keeps_focus()
  call writefile(['alpha'], 'Xavim-focus.txt', 'D')
  call avim#Setup()
  let panels = s:Panels()
  let agent = winbufnr(panels.main)
  let termbuf = winbufnr(panels.term)

  " The Diff Explorer, the File Explorer, the Agent and a file, with each way
  " to toggle.
  for where in ['diff', 'files', 'agent', 'file']
    if where == 'diff' || where == 'files'
      call avim#GotoView(where)
    elseif where == 'agent'
      call avim#Goto('main')
    else
      call avim#OpenFile('Xavim-focus.txt')
    endif
    let win = win_getid()
    let buf = bufnr()
    for how in [' t', ' t', ":tt\<CR>", ":tt\<CR>"]
      call feedkeys(how, 'xt')
      call assert_equal([win, buf], [win_getid(), bufnr()], where .. ' ' .. how)
      " The Agent stays ready for the panel keys, it does not take them.
      if where == 'agent'
        call assert_match('normal', term_getstatus(agent), how)
      endif
      " A terminal without the cursor keeps running.
      if win_id2win(win_getid()) > 0 && len(win_findbuf(termbuf)) == 1
        call assert_notmatch('normal', term_getstatus(termbuf), where)
      endif
    endfor
    call assert_equal(1, len(win_findbuf(termbuf)))
  endfor

  " Going to the terminal still goes there, also while it is hidden.  Hiding
  " it then leaves the cursor in the Main Panel, showing it keeps it there.
  call avim#HideTerminal()
  call avim#Goto('term')
  call assert_equal([termbuf, 'term'], [bufnr(), s:Panel()])
  call feedkeys(' t', 'xt')
  call assert_equal(panels.main, win_getid())
  call feedkeys(' t', 'xt')
  call assert_equal(panels.main, win_getid())
endfunc

" CTRL-` types in the Built-In Terminal: from every panel and mode, with the
" terminal hidden or shown.  Only while typing there it hides the terminal, see
" Test_avim_terminal_key_hides().
func Test_avim_terminal_key()
  call writefile(['alpha beta'], 'Xavim-key.txt', 'D')
  call avim#Setup()
  let panels = s:Panels()
  let agent = winbufnr(panels.main)
  let termbuf = winbufnr(panels.term)

  for hidden in [0, 1]
    for where in ['diff', 'files', 'agent', 'agent job', 'insert', 'visual', 'select', 'term']
      let msg = where .. ' ' .. hidden
      if where == 'term'
        if hidden
          continue
        endif
        call avim#Goto('term')
      elseif where == 'diff' || where == 'files'
        call avim#GotoView(where)
      elseif where =~ '^agent'
        call avim#GotoView('diff')
        while winbufnr(panels.main) != agent
          call feedkeys("\<S-Tab>", 'xt')
        endwhile
        call avim#Goto('main')
      else
        call avim#OpenFile('Xavim-key.txt')
      endif
      call feedkeys('', 'xt')
      if hidden
        call avim#HideTerminal()
        call assert_equal([], win_findbuf(termbuf), msg)
      endif
      if where == 'select'
        " Not together with the key: "gh" looks at what comes after it, and Vim
        " takes CTRL-` for CTRL-@ then.
        call feedkeys('gh', 'xt')
        call assert_equal('s', mode(), msg)
      endif
      let before = #{insert: 'A', visual: 'v'}->get(where, where =~ 'job' ? 'i' : '')
      call feedkeys(before .. "\<C-`>", 'xt')
      call assert_equal([termbuf, 'term'], [bufnr(), s:Panel()], msg)
      call assert_equal(1, len(win_findbuf(termbuf)), msg)
      call assert_match('^running$', term_getstatus(termbuf), msg)
      call assert_match('^running$', term_getstatus(agent), msg)
      call assert_equal(['alpha beta'], readfile('Xavim-key.txt'))
    endfor
  endfor
  call assert_equal(['alpha beta'], getbufline('Xavim-key.txt', 1, '$'))
  call assert_equal(0, getbufvar('Xavim-key.txt', '&modified'))

  " What many terminals send for it, where Vim and a job do not use that.
  for mode in ['n', 'x']
    call assert_match('TypeInTerminal', maparg('<C-@>', mode))
  endfor
  for mode in ['i', 't']
    call assert_equal('', maparg('<C-@>', mode))
  endfor
  call avim#GotoView('diff')
  call feedkeys("\<C-@>", 'xt')
  call assert_equal([termbuf, 'term'], [bufnr(), s:Panel()])
endfunc

" CTRL-` while typing in the Built-In Terminal hides it and goes to the Agent, in
" Standard Mode, also when a file is shown.  The shell keeps running.
func Test_avim_terminal_key_hides()
  call writefile(['alpha beta'], 'Xavim-key.txt', 'D')
  call avim#Setup()
  let panels = s:Panels()
  let agent = winbufnr(panels.main)
  let termbuf = winbufnr(panels.term)

  for where in ['agent', 'file', 'changed file']
    if where != 'agent'
      call avim#OpenFile('Xavim-key.txt')
      if where == 'changed file'
        call setline(1, 'changed')
      endif
    endif
    call avim#Goto('term')
    call feedkeys('', 'xt')
    call assert_equal([termbuf, 'term'], [bufnr(), s:Panel()], where)
    call feedkeys("i\<C-`>", 'xt')
    call assert_equal([], win_findbuf(termbuf), where)
    call assert_equal([panels.main, agent], [win_getid(), bufnr()], where)
    call assert_match('normal', term_getstatus(agent), where)
    call assert_equal('running', term_getstatus(termbuf), where)

    " And back again, the same shell.
    call feedkeys("\<C-`>", 'xt')
    call assert_equal([termbuf, 'term'], [bufnr(), s:Panel()], where)
    call assert_equal('running', term_getstatus(agent), where)
  endfor
  call assert_equal(['changed'], getbufline('Xavim-key.txt', 1, '$'))
  call assert_equal(['alpha beta'], readfile('Xavim-key.txt'))
  call setbufvar('Xavim-key.txt', '&modified', 0)
endfunc

" The mappings of the user stay, and a key that was chosen for something else.
func Test_avim_terminal_key_user_mapping()
  nnoremap <C-`> <Cmd>let g:avim_mine = 1<CR>
  let g:avim_leave_key = '<C-Space>'
  call avim#Setup()
  call assert_equal('<Cmd>let g:avim_mine = 1<CR>', maparg('<C-`>', 'n'))
  call assert_match('TypeInTerminal', maparg('<C-`>', 'i'))
  call assert_equal('', maparg('<C-@>', 'n'))
endfunc

" Output of a terminal is suspended in Terminal-Normal mode.  Only the
" terminal with the cursor may be in that mode, the other keeps running.
func Test_avim_terminals_keep_running()
  call avim#Setup()
  let panels = s:Panels()
  let mainbuf = winbufnr(panels.main)
  let termbuf = winbufnr(panels.term)
  call win_gotoid(panels.diff)

  call feedkeys(" m", 'xt')
  call assert_match('normal', term_getstatus(mainbuf))
  call assert_notmatch('normal', term_getstatus(termbuf))

  " <Tab> from the Main Panel lands in the terminal.
  call feedkeys("\<Tab>", 'xt')
  call assert_notmatch('normal', term_getstatus(mainbuf))
  call assert_match('normal', term_getstatus(termbuf))

  call feedkeys(" d", 'xt')
  call assert_notmatch('normal', term_getstatus(mainbuf))
  call assert_notmatch('normal', term_getstatus(termbuf))
endfunc

" Check that the three panels are still there, with the buffers and the jobs
" they had.
func s:AssertPanelsIntact(panels, bufs, count)
  call assert_equal(a:panels, s:Panels())
  call assert_equal(a:count, tabpagenr('$'))
  for name in keys(a:panels)
    call assert_equal(a:bufs[name], winbufnr(a:panels[name]))
    call assert_equal(name, getwinvar(a:panels[name], 'avim_panel'))
  endfor
  for name in ['main', 'term']
    call assert_match('^running', term_getstatus(a:bufs[name]))
  endfor
  call assert_true(bufloaded(a:bufs.diff))
endfunc

" None of the commands that close a window can close a panel.
func Test_avim_panels_cannot_be_closed()
  call avim#Setup()
  let panels = s:Panels()
  let bufs = map(copy(panels), {_, id -> winbufnr(id)})

  " These fail with EA1 in every panel.
  let cmds = ['quit', 'quit!', 'close', 'close!', 'hide', 'only', 'only!',
        \ 'bdelete', 'bdelete!', 'bwipeout!', 'bunload!', 'wincmd c', 'wincmd q', 'wincmd o', 'wincmd c', '1quit', '2close',
        \ '3hide']
  for name in keys(panels)
    for cmd in cmds
      call win_gotoid(panels[name])
      call assert_fails(cmd, 'EA1', cmd .. ' in ' .. name)
      call s:AssertPanelsIntact(panels, bufs, 1)
    endfor
  endfor

  " These cannot write a terminal buffer, which also leaves the panels.
  for name in keys(panels)
    call win_gotoid(panels[name])
    for cmd in ['xit', 'exit', 'wq', 'wq!', 'x!']
      try
        exe cmd
      catch /EA1\|E382\|E32\|E37/
      endtry
      call s:AssertPanelsIntact(panels, bufs, 1)
    endfor
  endfor

  " Also through key mappings and the buffer number
  call win_gotoid(panels.diff)
  for key in ["\<C-W>c", "\<C-W>q", "\<C-W>o", "\<C-W>\<C-C>", "ZZ", "ZQ"]
    try
      call feedkeys(key, 'xt')
    catch /EA1\|E382/
    endtry
    call s:AssertPanelsIntact(panels, bufs, 1)
  endfor
  for name in keys(bufs)
    call assert_fails('bdelete ' .. bufs[name], 'EA1')
    call assert_fails('bwipeout! ' .. bufs[name], 'EA1')
    call assert_fails('bunload! ' .. bufs[name], 'EA1')
  endfor
  call s:AssertPanelsIntact(panels, bufs, 1)
endfunc

func Test_avim_panels_cannot_be_closed_in_another_tab()
  call avim#Setup()
  let panels = s:Panels()
  let bufs = map(copy(panels), {_, id -> winbufnr(id)})

  tabnew
  for cmd in ['tabonly', 'tabonly!', '1tabclose', '1tabclose!', 'bwipeout! ' .. bufs.term]
    try
      exe cmd
    catch
    endtry
    call assert_equal(2, tabpagenr('$'), cmd)
  endfor
  tabfirst
  call s:AssertPanelsIntact(panels, bufs, 2)
  tabclose 2
  call s:AssertPanelsIntact(panels, bufs, 1)

  " closing the tab page with the panels fails, also when it is not the last
  tabnew
  tabfirst
  call assert_fails('tabclose', 'EA1')
  call s:AssertPanelsIntact(panels, bufs, 2)
endfunc

" Only the panels are protected: other windows can still be closed, also with
" ":only", which leaves the panels.
func Test_avim_other_windows_can_be_closed()
  call avim#Setup()
  let panels = s:Panels()
  let bufs = map(copy(panels), {_, id -> winbufnr(id)})
  let nwin = winnr('$')

  call win_gotoid(panels.main)
  help
  call assert_equal(nwin + 1, winnr('$'))
  close
  call assert_equal(nwin, winnr('$'))

  split Xother
  split Xother2
  call assert_equal(nwin + 2, winnr('$'))
  only
  call assert_equal(nwin + 1, winnr('$'))
  quit
  call assert_equal(nwin, winnr('$'))
  call s:AssertPanelsIntact(panels, bufs, 1)

  " an unrelated buffer can be deleted, this closes the window it is in
  split Xother3
  let buf = bufnr()
  call assert_equal(nwin + 1, winnr('$'))
  call win_gotoid(panels.diff)
  exe 'bwipeout ' .. buf
  call assert_false(bufexists(buf))
  call assert_equal(nwin, winnr('$'))
  call s:AssertPanelsIntact(panels, bufs, 1)
endfunc

" The job ending does not close the panel either.
func Test_avim_panel_job_ends()
  call avim#Setup()
  let panels = s:Panels()
  let termbuf = winbufnr(panels.term)
  call term_sendkeys(termbuf, "exit\<CR>")
  call WaitForAssert({-> assert_equal('finished', term_getstatus(termbuf))})
  call assert_equal(panels, s:Panels())
  call assert_equal(termbuf, winbufnr(panels.term))
endfunc

func Test_avim_diff_explorer()
  call s:MakeRepo()
  " modify, delete and add files
  call writefile(['one', 'TWO', 'three'], 'a.txt')
  call delete('sub/b.txt')
  call writefile(['new'], 'new.txt')

  call avim#Setup()
  let panels = s:Panels()
  let buf = winbufnr(panels.diff)
  call WaitForAssert({-> assert_match('new.txt', join(s:DiffLines(), "\n"))})
  let lines = s:DiffLines()

  " a tree, everything is closed.  The directories come first.
  call assert_equal([' Diff Explorer (3)', '', ' ▸ sub', ' · M a.txt', ' · ? new.txt'], s:Tree())
  call assert_match('^ Diff Explorer (3) *$', lines[0])
  call assert_match('^ . sub \+1 *$', lines[2])
  call assert_match('^ . M a.txt \++2 -1 *$', lines[3])
  " every line is as wide as the panel
  for line in lines
    call assert_equal(winwidth(panels.diff), strdisplaywidth(line))
  endfor

  " the lines are colored with text properties
  let types = map(prop_list(3, {'bufnr': buf}), {_, p -> p.type})
  call assert_equal(['AvimDirIcon', 'AvimSection', 'AvimCount'], types)
  let types = map(prop_list(4, {'bufnr': buf}), {_, p -> p.type})
  call assert_equal(['AvimFileIcon', 'AvimMod', 'AvimName', 'AvimAdd', 'AvimDel'], types)
  call assert_false(getbufvar(buf, '&modifiable'))

  " <CR> opens a directory, what is in it is below it
  call win_gotoid(panels.diff)
  call cursor(3, 1)
  call feedkeys("\<CR>", 'xt')
  let lines = s:DiffLines()
  call assert_equal([' Diff Explorer (3)', '', ' ▾ sub', '  · D b.txt', ' · M a.txt', ' · ? new.txt'], s:Tree())
  call assert_match('^  . D b.txt \++0 -1 *$', lines[3])
  " the cursor stays on the directory
  call assert_equal(3, line('.'))
  let types = map(prop_list(4, {'bufnr': buf}), {_, p -> p.type})
  call assert_equal(['AvimFileIcon', 'AvimDel', 'AvimName', 'AvimAdd', 'AvimDel'], types)

  " <CR> again closes it
  call feedkeys("\<CR>", 'xt')
  call assert_equal(5, len(s:DiffLines()))
  " so does <Space>, and "l" and "h"
  call feedkeys(' ', 'xt')
  call assert_equal(6, len(s:DiffLines()))
  call feedkeys('h', 'xt')
  call assert_equal(5, len(s:DiffLines()))
  call feedkeys('l', 'xt')
  call assert_equal(6, len(s:DiffLines()))
  " "l" on an open directory does nothing, "h" on a file goes to the directory
  call feedkeys('l', 'xt')
  call assert_equal(6, len(s:DiffLines()))
  call cursor(4, 1)
  call feedkeys('h', 'xt')
  call assert_equal(3, line('.'))
  call assert_equal(6, len(s:DiffLines()))

  " the explorer follows the repository, the open directory stays open
  call writefile(['more'], 'sub/c.txt')
  call WaitForAssert({-> assert_match('c.txt', join(s:DiffLines(), "\n"))})
  call assert_match('^ . sub \+2 *$', s:DiffLines()[2])
  call assert_equal('▾', strcharpart(s:Tree()[2], 1, 1))
  call system('git add -A')
  call system('git -c user.name=test -c user.email=test@example.com commit -q -m more')
  call WaitForAssert({-> assert_match('Working tree clean', join(s:DiffLines(), "\n"))})
  call assert_equal(3, len(s:DiffLines()))
endfunc

" Directories in directories, each opens a level at a time.  They are indented
" by a space, a directory shows by its icon and its color.
func Test_avim_diff_explorer_nested_directories()
  call s:MakeRepo()
  call mkdir('sub/deep/er', 'p')
  call writefile(['x'], 'sub/deep/er/e.txt')
  call writefile(['y'], 'sub/deep/d.txt')

  call avim#Setup()
  let panels = s:Panels()
  call WaitForAssert({-> assert_match('sub', join(s:DiffLines(), "\n"))})
  call assert_equal([' Diff Explorer (2)', '', ' ▸ sub'], s:Tree())

  call win_gotoid(panels.diff)
  call cursor(3, 1)
  call feedkeys('l', 'xt')
  " only the next level, the directory in it is closed
  call assert_equal([' Diff Explorer (2)', '', ' ▾ sub', '  ▸ deep'], s:Tree())
  call cursor(4, 1)
  call feedkeys('l', 'xt')
  call cursor(5, 1)
  call feedkeys('l', 'xt')
  call assert_equal([
        \ ' ▾ sub',
        \ '  ▾ deep',
        \ '   ▾ er',
        \ '    · ? e.txt',
        \ '   · ? d.txt'], s:Tree()[2 : ])
  " closing the top one hides all, the others stay open
  call cursor(3, 1)
  call feedkeys('h', 'xt')
  call assert_equal(3, len(s:DiffLines()))
  call feedkeys('l', 'xt')
  call assert_equal(7, len(s:DiffLines()))
endfunc

" Git may still be busy with the directory that was left.  What it says about
" that is not shown, and the new directory does not wait for the next refresh.
func Test_avim_diff_explorer_other_directory()
  call s:MakeRepo()
  call writefile(['x'], 'first.txt')
  call avim#Setup()
  call s:MakeRepo()
  call writefile(['x'], 'second.txt')
  let start = reltime()
  call avim#Refresh()
  call WaitForAssert({-> assert_match('first\|second', join(s:DiffLines(), "\n"))})
  call assert_equal([' Diff Explorer (1)', '', ' · ? second.txt'], s:Tree())
  " the timer does it after two seconds
  call assert_true(reltimefloat(reltime(start)) < 1.5)
  " the repository is the new one too
  call avim#OpenFile('a.txt')
  call setline(1, 'changed')
  call WaitForAssert({-> assert_match('AvimAdd', execute('sign place group=avim'))})
endfunc

func Test_avim_diff_explorer_no_repository()
  let dir = tempname()
  call mkdir(dir, 'p')
  exe 'cd ' .. fnameescape(dir)

  call avim#Setup()
  call WaitForAssert({-> assert_match('Not a git repository', join(s:DiffLines(), "\n"))})
  call assert_equal(3, len(s:DiffLines()))
endfunc

func Test_avim_diff_explorer_long_names()
  call s:MakeRepo()
  let name = repeat('long', 20) .. '.txt'
  call writefile(['x'], name)

  call avim#Setup()
  call WaitForAssert({-> assert_match('long', join(s:DiffLines(), "\n"))})
  " the name is shortened to fit the panel
  let line = s:DiffLines()[-1]
  call assert_match('^ . ? long.*… *$', line)
  call assert_equal(winwidth(s:Panels().diff), strdisplaywidth(line))
endfunc

func Test_avim_borders()
  call avim#Setup()
  let panels = s:Panels()
  redraw!

  call assert_equal(2, &laststatus)
  call assert_equal('#b7c83d', hlget('StatusLine')[0].guifg)
  " all the borders have the green of the ribbon
  let ribbon = hlget('AvimRibbon')[0]
  for name in ['StatusLine', 'StatusLineNC', 'StatusLineTerm', 'StatusLineTermNC', 'VertSplit']
    let hl = hlget(name)[0]
    call assert_equal(ribbon.guibg, hl.guifg, name)
    call assert_equal(ribbon.ctermbg, hl.ctermfg, name)
  endfor

  " status line below the Main Panel
  let [row, col] = win_screenpos(panels.main)
  let hline = row + winheight(panels.main)
  call assert_equal('─', screenstring(hline, col))
  call assert_equal('─', screenstring(hline, col + 10))
  " vertical separator between the Diff Explorer and the other panels
  call assert_equal('│', screenstring(row, col - 1))
  call assert_equal('│', screenstring(hline, col - 1))
  " the same color for the line of the current panel, for the line of a panel
  " that is not current and for the vertical line
  let [drow, dcol] = win_screenpos(panels.diff)
  let diffline = drow + winheight(panels.diff)
  call assert_equal(panels.main, win_getid())
  call assert_equal(screenattr(hline, col + 10), screenattr(diffline, dcol + 2))
  call assert_equal(screenattr(hline, col + 10), screenattr(row, col - 1))
endfunc

" Text on a screen line.
func s:ScreenLine(row)
  return join(map(range(1, &columns), {_, col -> screenstring(a:row, col)}), '')
endfunc

func Test_avim_ribbon()
  call avim#Setup()
  redraw!
  call assert_equal(2, &showtabline)
  call assert_match('^ aVim ', s:ScreenLine(1))
  call assert_equal('#b7c83d', hlget('AvimRibbon')[0].guibg)
  " the ribbon is all green
  let attr = screenattr(1, 1)
  call assert_equal(attr, screenattr(1, 2))
  call assert_equal(attr, screenattr(1, &columns))
endfunc

func Test_avim_branch_at_bottom_of_diff_explorer()
  call s:MakeRepo()
  let branch = trim(system('git branch --show-current'))
  call avim#Setup()
  let panels = s:Panels()
  call WaitForAssert({-> assert_match('Diff Explorer', join(s:DiffLines(), "\n"))})
  redraw!

  " the border below the Diff Explorer, at the bottom of the screen
  let [row, col] = win_screenpos(panels.diff)
  let bottom = row + winheight(panels.diff)
  call assert_equal(&lines - 1, bottom)
  call assert_match('^── \* ' .. branch .. ' ─', s:ScreenLine(bottom))
  " not in the list
  call assert_notmatch(branch, join(s:DiffLines(), "\n"))

  " it follows the checked out branch
  call system('git checkout -q -b other-branch')
  call WaitForAssert({-> assert_match('\* other-branch', (execute('redraw!') .. s:ScreenLine(bottom)))})
endfunc

" The text of the tabs of the Main Panel, and the active tab.
func s:TabBar()
  let panels = s:Panels()
  let buf = winbufnr(panels.tabs)
  let line = getbufline(buf, 1)[0]
  let active = ''
  for p in prop_list(1, {'bufnr': buf})
    if p.type == 'AvimTabActive'
      let active = trim(strpart(line, p.col - 1, p.length))
    endif
  endfor
  return [substitute(trim(line), ' \+', ' ', 'g'), active]
endfunc

func Test_avim_main_panel_tabs()
  call s:MakeRepo()
  call writefile(['one', 'TWO'], 'a.txt')
  call avim#Setup()
  let panels = s:Panels()
  let agent = winbufnr(panels.main)

  " the Agent is the first tab, always
  call assert_equal(['Agent'], avim#TabLabels())
  call assert_equal(['Agent', 'Agent'], s:TabBar())
  call WaitForAssert({-> assert_match('a.txt', join(s:DiffLines(), "\n"))})

  call avim#OpenFile('sub/b.txt')
  call avim#OpenFile('a.txt')
  call assert_equal(['Agent', 'b.txt', 'a.txt'], avim#TabLabels())
  call assert_equal(['Agent b.txt a.txt', 'a.txt'], s:TabBar())
  call assert_equal(panels.main, win_getid())
  call assert_equal('a.txt', fnamemodify(bufname(), ':t'))

  " it is drawn
  redraw!
  call assert_match('│ Agent  b.txt  a.txt ', s:ScreenLine(win_screenpos(panels.tabs)[0]))

  " a modified file shows
  call setline(1, 'changed')
  doautocmd TextChanged
  call assert_equal(['Agent b.txt a.txt +', 'a.txt +'], s:TabBar())
  silent write
  doautocmd BufWritePost
  call assert_equal(['Agent b.txt a.txt', 'a.txt'], s:TabBar())

  " Shift-Tab goes through the tabs, the Agent tab is the first
  call feedkeys("\<S-Tab>", 'xt')
  call assert_equal(agent, winbufnr(panels.main))
  call assert_equal(panels.main, win_getid())
  call assert_equal('Agent', s:TabBar()[1])
  call feedkeys("\<S-Tab>", 'xt')
  call assert_equal('b.txt', fnamemodify(bufname(winbufnr(panels.main)), ':t'))
  call assert_equal('b.txt', s:TabBar()[1])
  call feedkeys("\<S-Tab>", 'xt')
  call assert_equal('a.txt', fnamemodify(bufname(winbufnr(panels.main)), ':t'))
  call feedkeys("\<S-Tab>", 'xt')
  call assert_equal(agent, winbufnr(panels.main))
  " the job still runs while it is not shown
  call feedkeys("\<S-Tab>", 'xt')
  call assert_match('^running', term_getstatus(agent))

  " a simple Tab still goes to the next panel, not to the tab line
  call feedkeys("\<Tab>", 'xt')
  call assert_equal('term', s:Panel())
  call feedkeys("\<Tab>", 'xt')
  call assert_equal('diff', s:Panel())
  call feedkeys("\<Tab>", 'xt')
  call assert_equal('main', s:Panel())

  " the Agent cannot be deleted while it is not shown
  call assert_fails('bdelete! ' .. agent, 'EA1')
  call assert_fails('bwipeout! ' .. agent, 'EA1')
  call assert_true(bufexists(agent))
endfunc

func Test_avim_open_file_from_diff_explorer()
  call s:MakeRepo()
  call writefile(['one', 'TWO', 'three'], 'a.txt')
  call delete('sub/b.txt')
  call writefile(['new'], 'new.txt')
  call avim#Setup()
  let panels = s:Panels()
  call WaitForAssert({-> assert_match('new.txt', join(s:DiffLines(), "\n"))})
  " the file in a directory shows after opening the directory
  call win_gotoid(panels.diff)
  call cursor(match(s:Tree(), '▸ sub') + 1, 1)
  call feedkeys("\<CR>", 'xt')
  call assert_match('b.txt', join(s:DiffLines(), "\n"))
  let lines = s:DiffLines()
  let a_lnum = match(lines, 'a.txt') + 1
  let new_lnum = match(lines, 'new.txt') + 1
  let b_lnum = match(lines, 'b.txt') + 1

  " Enter opens the file in a new tab of the Main Panel
  call win_gotoid(panels.diff)
  call cursor(a_lnum, 1)
  call feedkeys("\<CR>", 'xt')
  call assert_equal(panels.main, win_getid())
  call assert_equal('a.txt', fnamemodify(bufname(), ':t'))
  call assert_equal(['Agent', 'a.txt'], avim#TabLabels())

  " so does Space
  call win_gotoid(panels.diff)
  call cursor(new_lnum, 1)
  call feedkeys(' ', 'xt')
  call assert_equal(panels.main, win_getid())
  call assert_equal('new.txt', fnamemodify(bufname(), ':t'))
  call assert_equal(['Agent', 'a.txt', 'new.txt'], avim#TabLabels())

  " a file that is open already is not opened again
  let nbufs = len(getbufinfo({'buflisted': 1}))
  call win_gotoid(panels.diff)
  call cursor(a_lnum, 1)
  call feedkeys("\<CR>", 'xt')
  call assert_equal('a.txt', fnamemodify(bufname(), ':t'))
  call assert_equal(nbufs, len(getbufinfo({'buflisted': 1})))
  call assert_equal(['Agent', 'a.txt', 'new.txt'], avim#TabLabels())

  " a deleted file cannot be opened, other lines do nothing
  call win_gotoid(panels.diff)
  call cursor(b_lnum, 1)
  call feedkeys("\<CR>", 'xt')
  call assert_equal(panels.diff, win_getid())
  call assert_match('b.txt was deleted', execute('messages'))
  call cursor(1, 1)
  call feedkeys("\<CR>", 'xt')
  call assert_equal(panels.diff, win_getid())
endfunc

func Test_avim_file_has_line_numbers_always()
  " OptionSet is not triggered while Vim is starting up
  call test_override('starting', 1)
  call s:MakeRepo()
  call writefile(['one', 'TWO'], 'a.txt')
  call avim#Setup()
  let panels = s:Panels()
  call WaitForAssert({-> assert_match('a.txt', join(s:DiffLines(), "\n"))})
  call avim#OpenFile('a.txt')
  call assert_true(&number)

  " when turned off, it comes back
  setlocal nonumber
  call assert_true(&number)
  set nonumber
  call assert_true(&number)
  call assert_equal('number', &l:number ? 'number' : 'nonumber')

  " also when the file is shown again, and for other windows
  call feedkeys("\<S-Tab>", 'xt')
  call feedkeys("\<S-Tab>", 'xt')
  call assert_true(&number)
  split Xplain
  call assert_true(&number)
  close
  " the panels that are no files have none
  call assert_false(getwinvar(panels.diff, '&number'))
  call assert_false(getwinvar(panels.term, '&number'))
  call win_gotoid(panels.main)
  call feedkeys("\<S-Tab>", 'xt')
  call assert_equal('terminal', &buftype)
  call assert_false(&number)
  call test_override('starting', 0)
endfunc

" Lines that were removed are shown in red above the lines that were added, in
" green, like in a pull request.
func Test_avim_inline_diff()
  call s:MakeRepo()
  call writefile(['one', 'TWO', 'three'], 'a.txt')
  call avim#Setup()
  let panels = s:Panels()
  call WaitForAssert({-> assert_match('a.txt', join(s:DiffLines(), "\n"))})
  call avim#OpenFile('a.txt')
  let buf = bufnr()
  call WaitForAssert({-> assert_equal([2], get(b:, 'avim_hunks', []))})

  " lines 2 and 3 were added
  let signs = sign_getplaced(buf, {'group': 'avim'})[0].signs
  call assert_equal([2, 3], map(copy(signs), {_, s -> s.lnum}))
  call assert_equal(['AvimAdd', 'AvimAdd'], map(copy(signs), {_, s -> s.name}))
  call assert_equal('AvimDiffAdd', sign_getdefined('AvimAdd')[0].linehl)

  " the line that was removed is above line 2
  let props = prop_list(2, {'bufnr': buf})
  call assert_equal(1, len(props))
  call assert_equal('AvimDelLine', props[0].type)
  call assert_equal('above', props[0].text_align)
  call assert_match('^- two \+$', props[0].text)
  call assert_equal([], prop_list(1, {'bufnr': buf}))

  " the buffer is not changed by this
  call assert_false(&modified)
  call assert_equal(['one', 'TWO', 'three'], getline(1, '$'))
  call assert_equal(['AvimDiffDel'], map(prop_type_list(), {_, t -> prop_type_get(t).highlight})->filter({_, h -> h == 'AvimDiffDel'}))

  " it follows what is typed
  call setline(3, 'three')
  call append(3, 'four')
  doautocmd TextChanged
  call assert_equal([2], b:avim_hunks)
  call assert_equal([2, 3, 4], map(sign_getplaced(buf, {'group': 'avim'})[0].signs, {_, s -> s.lnum}))
  call setline(2, 'two')
  call setline(3, 'three')
  doautocmd TextChanged
  call assert_equal([3], b:avim_hunks)
  call deletebufline(buf, 3, 4)
  doautocmd TextChanged
  call assert_equal([], b:avim_hunks)
  call assert_equal([], sign_getplaced(buf, {'group': 'avim'})[0].signs)
  call assert_equal([], prop_list(2, {'bufnr': buf}))
endfunc

func Test_avim_inline_diff_new_file_and_deleted_lines()
  call s:MakeRepo()
  " a new file is all added
  call writefile(['x', 'y'], 'new.txt')
  " the last line of a file was removed, and the first of another
  call writefile(['one'], 'a.txt')
  call writefile([], 'sub/b.txt')
  call avim#Setup()
  call WaitForAssert({-> assert_match('new.txt', join(s:DiffLines(), "\n"))})

  call avim#OpenFile('new.txt')
  call WaitForAssert({-> assert_equal([1], get(b:, 'avim_hunks', []))})
  call assert_equal([1, 2], map(sign_getplaced(bufnr(), {'group': 'avim'})[0].signs, {_, s -> s.lnum}))
  call assert_equal([], prop_list(1, {'bufnr': bufnr()}))

  " at the end of the file the removed line goes below the last line
  call avim#OpenFile('a.txt')
  call WaitForAssert({-> assert_equal([1], get(b:, 'avim_hunks', []))})
  call assert_equal([], sign_getplaced(bufnr(), {'group': 'avim'})[0].signs)
  let props = prop_list(1, {'bufnr': bufnr()})
  call assert_equal(1, len(props))
  call assert_equal('below', props[0].text_align)
  call assert_match('^- two \+$', props[0].text)

  " the first line was removed
  call avim#OpenFile('sub/b.txt')
  call WaitForAssert({-> assert_equal([1], get(b:, 'avim_hunks', []))})
  call assert_match('^- bee \+$', prop_list(1, {'bufnr': bufnr()})[0].text)
endfunc

func Test_avim_inline_diff_not_in_repository()
  call s:MakeRepo()
  call writefile(['aaa'], 'a.txt')
  call avim#Setup()
  call WaitForAssert({-> assert_match('a.txt', join(s:DiffLines(), "\n"))})
  call avim#OpenFile(tempname())
  call assert_equal([], get(b:, 'avim_hunks', []))
  call assert_equal([], get(getbufinfo(bufnr())[0], 'signs', []))
  call assert_true(&number)
endfunc

func Test_avim_jump_to_changes()
  call s:MakeRepo()
  call writefile(map(range(1, 12), {_, v -> 'line' .. v}), 'many.txt')
  call system('git add many.txt && git -c user.name=test -c user.email=test@example.com commit -q -m many')
  let lines = readfile('many.txt')
  let lines[1] = 'changed 2'
  let lines[5] = 'changed 6'
  call remove(lines, 8)
  let lines[9] = 'changed 11'
  call writefile(lines, 'many.txt')

  call avim#Setup()
  call WaitForAssert({-> assert_match('many.txt', join(s:DiffLines(), "\n"))})
  call avim#OpenFile('many.txt')
  call WaitForAssert({-> assert_equal([2, 6, 9, 10], get(b:, 'avim_hunks', []))})
  call cursor(1, 1)

  " Shift-Down and Shift-Right: the next change
  let seen = []
  for key in ["\<S-Down>", "\<S-Right>", "\<S-Down>", "\<S-Right>"]
    call feedkeys(key, 'xt')
    call add(seen, line('.'))
  endfor
  call assert_equal([2, 6, 9, 10], seen)
  " there are no more
  call feedkeys("\<S-Down>", 'xt')
  call assert_equal(10, line('.'))
  call assert_match('no more changes below', execute('messages'))

  " Shift-Up and Shift-Left: the previous change
  let seen = []
  for key in ["\<S-Up>", "\<S-Left>", "\<S-Up>", "\<S-Left>"]
    call feedkeys(key, 'xt')
    call add(seen, line('.'))
  endfor
  call assert_equal([9, 6, 2, 2], seen)
  call assert_match('no more changes above', execute('messages'))

  " from the middle of a change
  call cursor(7, 1)
  call feedkeys("\<S-Down>", 'xt')
  call assert_equal(9, line('.'))
  call cursor(7, 1)
  call feedkeys("\<S-Up>", 'xt')
  call assert_equal(6, line('.'))

  " the keys are only in the files
  call win_gotoid(s:Panels().diff)
  call assert_equal('', maparg('<S-Down>', 'n'))
endfunc

" "u" on a change asks whether to undo it, elsewhere it is the undo of Vim.
func Test_avim_undo_change()
  call s:SkipSmallScreen()
  call s:MakeRepo()
  let orig = map(range(1, 14), {_, v -> 'line' .. v})
  call writefile(orig, 'many.txt')
  call system('git add many.txt && git -c user.name=test -c user.email=test@example.com commit -q -m many')
  " 2 is changed, 5 and 6 are new, line7 and line8 are gone before 9, the last
  " line is gone
  let lines = ['line1', 'changed 2', 'line3', 'line4', 'new a', 'new b',
        \ 'line5', 'line6'] + orig[8 : 12]
  call writefile(lines, 'many.txt')
  call avim#Setup()
  call WaitForAssert({-> assert_match('many.txt', join(s:DiffLines(), "\n"))})
  call avim#OpenFile('many.txt')
  call WaitForAssert({-> assert_equal([2, 5, 9, 13], get(b:, 'avim_hunks', []))})

  " The question.  No, <Esc> and "n" change nothing.
  for [lnum, title] in [[2, 'changes in line 2'], [5, 'changes in lines 5-6'],
        \ [6, 'changes in lines 5-6'], [9, 'deletion above line 9'],
        \ [13, 'deletion below line 13']]
    for key in ["\<Esc>", 'n', "\<Tab>\<CR>"]
      call cursor(lnum, 1)
      call feedkeys('u', 'xt')
      call assert_true(avim#close#IsOpen(), title)
      call assert_equal(['Undo ' .. title .. '?', '', 'Yes      No'],
            \ map(s:NameDlg(), {_, l -> trim(l)}))
      call feedkeys(key, 'xt')
      call assert_false(avim#close#IsOpen())
      call assert_equal([lines, 0], [getline(1, '$'), &modified])
    endfor
  endfor

  " It takes back what was just typed, which is a change too.
  for lnum in [2, 3]
    call cursor(lnum, 1)
    call feedkeys("xu", 'xt')
    call assert_false(avim#close#IsOpen())
    call assert_equal([lines, 0], [getline(1, '$'), &modified])
  endfor
  " With a count, and not on a change, it is the undo of Vim as well.
  call feedkeys("x", 'xt')
  write
  call cursor(2, 1)
  call feedkeys("1u", 'xt')
  call assert_false(avim#close#IsOpen())
  call assert_equal(lines, getline(1, '$'))
  write
  call cursor(4, 1)
  call feedkeys('u', 'xt')
  call assert_false(avim#close#IsOpen())
  call assert_equal(lines, getline(1, '$'))

  " Yes undoes only that change, and writes the file.
  call cursor(6, 1)
  call feedkeys("u\<CR>", 'xt')
  call remove(lines, 4, 5)
  call assert_equal([lines, lines], [getline(1, '$'), readfile('many.txt')])
  call assert_equal([5, 0], [line('.'), &modified])
  call assert_equal([2, 7, 11], b:avim_hunks)
  call assert_match('undone and saved', execute('1messages'))
  " "u" again gets it back, the cursor is not on a change
  call feedkeys('u', 'xt')
  call assert_false(avim#close#IsOpen())
  call assert_equal('new a', getline(5))
  call feedkeys("\<C-R>", 'xt')
  call assert_equal(lines, getline(1, '$'))
  write

  " removed lines, in the middle and at the end
  call cursor(7, 1)
  call feedkeys('uy', 'xt')
  call assert_equal(['line6', 'line7', 'line8', 'line9'], getline(6, 9))
  call cursor('$', 1)
  call feedkeys('uy', 'xt')
  call assert_equal(['line13', 'line14'], getline(13, '$'))

  " the last one, the file is as it was
  call cursor(2, 1)
  call feedkeys('uy', 'xt')
  call assert_equal([orig, orig], [getline(1, '$'), readfile('many.txt')])
  call WaitForAssert({-> assert_notmatch(' many.txt', join(s:DiffLines(), "\n"))})

  " it cannot be written
  call setline(1, 'changed')
  write
  setlocal readonly
  call feedkeys("gguy", 'xt')
  call assert_equal(['line1', 1], [getline(1), &modified])
  call assert_match('undone, not saved', execute('1messages'))
  setlocal noreadonly
  write

  " a file that is not in HEAD, there is nothing to go back to
  call writefile(['new'], 'new.txt')
  call avim#OpenFile('new.txt')
  call WaitForAssert({-> assert_equal([1], get(b:, 'avim_hunks', []))})
  call setline(1, 'newer')
  write
  call feedkeys('u', 'xt')
  call assert_false(avim#close#IsOpen())
  call assert_equal('new', getline(1))
  write

  " the key is only in the files
  call win_gotoid(s:Panels().diff)
  call assert_equal('', maparg('u', 'n'))
endfunc

" The agent writes the file while it is shown, or while the dialog is open.
func Test_avim_undo_change_newer_file()
  call s:SkipSmallScreen()
  call s:MakeRepo()
  call writefile(['ONE', 'two'], 'a.txt')
  call avim#Setup()
  call WaitForAssert({-> assert_match('a.txt', join(s:DiffLines(), "\n"))})
  call avim#OpenFile('a.txt')
  call WaitForAssert({-> assert_equal([1], get(b:, 'avim_hunks', []))})

  call writefile(['ONE', 'two', 'three'], 'a.txt')
  call feedkeys('u', 'xt')
  call assert_false(avim#close#IsOpen())
  call assert_match('loaded again', execute('1messages'))
  call assert_equal(['ONE', 'two', 'three'], getline(1, '$'))
  call assert_equal([1, 3], b:avim_hunks)
  call assert_equal(-1, &l:autoread)

  " what was asked about is different now
  call feedkeys('u', 'xt')
  call assert_true(avim#close#IsOpen())
  call writefile(['ONE and more', 'two', 'three'], 'a.txt')
  call feedkeys('y', 'xt')
  call assert_match('nothing is undone', execute('1messages'))
  call assert_equal(['ONE and more', 'two', 'three'], getline(1, '$'))

  " another part changed, that stays
  call feedkeys('u', 'xt')
  call writefile(['ONE and more', 'two', 'three', 'four'], 'a.txt')
  call feedkeys('y', 'xt')
  call assert_equal(['one', 'two', 'three', 'four'], readfile('a.txt'))
  call assert_equal(['one', 'two', 'three', 'four'], getline(1, '$'))
endfunc

" The lines of HEAD are put back in the encoding of the file.
func Test_avim_undo_change_encoding()
  call s:SkipSmallScreen()
  call s:MakeRepo()
  let save_fencs = &fileencodings
  set fileencodings=ucs-bom,utf-8,latin1
  try
    let files = {
          \ 'latin1.txt': 0z636166E90A74776F0A,
          \ 'bom.txt': 0zEFBBBF636166C3A90A74776F0A,
          \ 'dos.txt': 0z636166C3A90D0A74776F0D0A}
    for [name, bytes] in items(files)
      call writefile(bytes, name)
    endfor
    call system('git add . && git -c user.name=test -c user.email=test@example.com -c core.autocrlf=false commit -q -m enc')
    call avim#Setup()
    call WaitForAssert({-> assert_match('clean', join(s:DiffLines(), "\n"))})
    for [name, bytes] in items(files)
      call avim#OpenFile(name)
      call assert_equal("caf\u00e9", getline(1), name)
      call WaitForAssert({-> assert_equal(2, len(get(b:, 'avim_head', [])))})
      " no change where there is none
      call assert_equal([], b:avim_hunks, name)
      call setline(1, 'changed')
      write
      call cursor(1, 1)
      call feedkeys('uy', 'xt')
      call assert_equal(bytes, readblob(name), name)
      call assert_equal([], b:avim_hunks, name)
    endfor
  finally
    let &fileencodings = save_fencs
  endtry
endfunc

" The lines of the dialog for a comment.
func s:CommentDlg()
  return map(getbufline(winbufnr(avim#comment#Popup()), 1, '$'), {_, l -> trim(l)})
endfunc

" The label of the button with the focus there, '' for the text area.
func s:CommentFocus()
  let buf = winbufnr(avim#comment#Popup())
  for lnum in range(1, len(getbufline(buf, 1, '$')))
    for p in prop_list(lnum, {'bufnr': buf})
      if p.type == 'AvimDlgBtnFocus'
        return trim(strpart(getbufline(buf, lnum)[0], p.col - 1, p.length))
      endif
    endfor
  endfor
  return ''
endfunc

" The lines of the current buffer that are blue.
func s:Commented()
  return map(sign_getplaced(bufnr(), {'group': 'avim_comment'})[0].signs, {_, s -> s.lnum})
endfunc

" <Space>r in a file: type a comment for the agent, change it and clear it.
func Test_avim_comment_dialog()
  call s:SkipSmallScreen()
  call s:MakeRepo()
  call writefile(['one', "\tnew line", 'two'], 'a.txt')
  call avim#Setup()
  call avim#OpenFile('a.txt')
  call WaitForAssert({-> assert_equal([2], get(b:, 'avim_hunks', []))})
  let save_ve = &t_ve

  " nothing is kept without a text, with <Esc> and with Cancel
  call cursor(2, 1)
  call feedkeys(' r', 'xt')
  call assert_true(avim#comment#IsOpen())
  call assert_equal('', &t_ve)
  let lines = s:CommentDlg()
  call assert_equal(['Comment on a.txt:2', 'new line', ''], lines[0:2])
  call assert_equal('Save comment    Save and send to agent    Cancel', lines[-1])
  call assert_equal('', s:CommentFocus())
  call feedkeys("\<Tab>\<CR>", 'xt')
  call assert_true(avim#comment#IsOpen())
  call assert_equal('Type a comment.', s:CommentDlg()[-2])
  call feedkeys("text\<Tab>\<Tab>", 'xt')
  call assert_equal('Save and send to agent', s:CommentFocus())
  call feedkeys("\<Right>", 'xt')
  call assert_equal('Cancel', s:CommentFocus())
  call feedkeys("\<CR>", 'xt')
  call assert_false(avim#comment#IsOpen())
  call feedkeys(" rtext\<Esc>", 'xt')
  call assert_false(avim#comment#IsOpen())
  call assert_equal([0, []], [avim#comment#Total(), s:Commented()])
  call assert_equal(save_ve, &t_ve)

  " Save comment.  The line is blue, the text of the file is the same.
  call feedkeys(" rfirst\<CR>second\<Tab>\<CR>", 'xt')
  call assert_false(avim#comment#IsOpen())
  call assert_equal([1, [2]], [avim#comment#Total(), s:Commented()])
  call assert_equal(['one', "\tnew line", 'two'], getline(1, '$'))
  call assert_false(&modified)
  redraw
  let row = screenpos(0, 2, 1).row
  let col = win_screenpos(0)[1] + 20
  let blue = screenattr(row, col)
  call assert_notequal(screenattr(screenpos(0, 1, 1).row, col), blue)

  " also a line that was not changed, in the same blue
  call cursor(3, 1)
  call feedkeys(" rother\<Tab>", 'xt')
  call assert_equal('1 more comment in 1 file', s:CommentDlg()[-2])
  call feedkeys("\<CR>", 'xt')
  call assert_equal([2, 3], s:Commented())
  redraw
  call assert_equal(blue, screenattr(screenpos(0, 3, 1).row, col))
  " the marks of the changes are made again, the comments stay
  doautocmd VimResized
  call assert_equal([2, 3], s:Commented())

  " the same key changes it, there is one more button
  call cursor(2, 1)
  call feedkeys(' r', 'xt')
  let lines = s:CommentDlg()
  call assert_equal(['first', 'second'], lines[3:4])
  call assert_equal('Save comment    Save and send to agent    Clear comment    Cancel',
        \ lines[-1])
  call feedkeys("\<C-U>2nd\<Tab>\<CR>", 'xt')
  call assert_equal(2, avim#comment#Total())
  call feedkeys(' r', 'xt')
  call assert_equal(['first', '2nd'], s:CommentDlg()[3:4])
  " an empty one is not saved, there is a button to clear it
  call feedkeys("\<C-U>\<BS>\<C-U>\<Tab>\<CR>", 'xt')
  call assert_equal('Type a comment, or use "Clear comment".', s:CommentDlg()[-2])
  call feedkeys("\<Esc>", 'xt')
  call feedkeys(' r', 'xt')
  call assert_equal(['first', '2nd'], s:CommentDlg()[3:4])

  " Clear comment is only for this one, the line is green again
  call feedkeys("\<S-Tab>\<S-Tab>", 'xt')
  call assert_equal('Clear comment', s:CommentFocus())
  call feedkeys("\<CR>", 'xt')
  call assert_false(avim#comment#IsOpen())
  call assert_equal([1, [3]], [avim#comment#Total(), s:Commented()])
  redraw
  call assert_notequal(blue, screenattr(screenpos(0, 2, 1).row, col))
  call assert_match('AvimAdd', execute('sign place group=avim'))

  " the key renames in the File Explorer, and is not in the Diff Explorer
  call win_gotoid(s:Panels().diff)
  call assert_match('<Nop>', maparg('<Space>r', 'n'))

  " a file without a name cannot be told to the agent
  call feedkeys(' n', 'xt')
  call feedkeys(' r', 'xt')
  call assert_false(avim#comment#IsOpen())
  call assert_match('save the file first', execute('1messages'))
endfunc

" Long lines are wrapped, the text area scrolls, pasted text is only text.
func Test_avim_comment_text_area()
  call s:SkipSmallScreen()
  call s:MakeRepo()
  call avim#Setup()
  call avim#OpenFile('a.txt')
  let words = repeat('word ', 20) .. 'end'
  call feedkeys(' r' .. words, 'xt')
  let rows = s:CommentDlg()[3:4]
  call assert_equal(words, join(rows, ' '))
  call assert_match('^word.*word$', rows[0])
  " up and down are by rows, and there is room for the cursor
  call feedkeys("\<Up>\<Home>A\<End>B\<Up>\<Up>\<Down>\<End>C", 'xt')
  call assert_equal('A' .. words .. 'BC', join(s:CommentDlg()[3:4], ' '))
  " a word that does not fit in a row, and wide characters
  call feedkeys("\<C-U>" .. repeat("\u65e5", 50), 'xt')
  call assert_equal(repeat("\u65e5", 50), join(s:CommentDlg()[3:4], ''))
  call feedkeys("\<C-U>", 'xt')
  for i in range(1, 20)
    call feedkeys(i .. "\<CR>", 'xt')
  endfor
  let lines = s:CommentDlg()
  call assert_equal('', lines[-3])
  call assert_equal('20', lines[-4])
  for i in range(20)
    call feedkeys("\<Up>", 'xt')
  endfor
  call assert_equal(['1', '2', '3'], s:CommentDlg()[3:5])
  call feedkeys("\<Esc>", 'xt')

  " a tab and a line break in a paste do not go to the buttons
  call feedkeys(" r\<PasteStart>if x\<CR>\<Tab>y\<PasteEnd>z", 'xt')
  call assert_equal('', s:CommentFocus())
  call assert_equal('if x', s:CommentDlg()[3])
  call assert_match('^    yz ', getbufline(winbufnr(avim#comment#Popup()), 5)[0])
  call feedkeys("\<Esc>", 'xt')

  " in a small window the buttons take more rows
  let save_columns = &columns
  let &columns = 50
  call feedkeys(' rtext', 'xt')
  call assert_match('Save comment', join(s:CommentDlg()))
  call assert_match('Cancel', join(s:CommentDlg()))
  call assert_notmatch('Save comment.*Cancel', s:CommentDlg()[-2])
  let &columns = save_columns
  doautocmd VimResized
  call assert_equal('Save comment    Save and send to agent    Cancel', s:CommentDlg()[-1])
  call feedkeys("\<Esc>", 'xt')
endfunc

" The comments of all the files go to the agent together, also of a file that
" was closed, and are gone then.
func Test_avim_comment_send()
  call s:SkipSmallScreen()
  let dir = s:MakeRepo()
  call writefile(map(range(1, 9), {_, v -> 'line' .. v}), 'sub/b.txt')
  call system('git add . && git -c user.name=test -c user.email=test@example.com commit -q -m more')
  call writefile(['line1', 'line2', 'line5', 'line6', 'line7', 'line8', 'line9'], 'sub/b.txt')
  let g:avim_harness = 'stty raw -echo; printf "\033[?2004hREADY:"; exec cat -v > got'
  call avim#Setup()
  call assert_equal('', avim#comment#Prompt(getcwd()))

  call avim#OpenFile('sub/b.txt')
  call WaitForAssert({-> assert_equal([3], get(b:, 'avim_hunks', []))})
  call cursor(6, 1)
  call feedkeys(" rlater\<Tab>\<CR>", 'xt')
  call cursor(3, 1)
  call feedkeys(" rwhy are\<CR>these gone?\<Tab>\<CR>", 'xt')
  let sub = bufnr()
  call feedkeys(' x', 'xt')
  call assert_false(buflisted(sub))

  call avim#OpenFile('a.txt')
  call cursor(2, 1)
  call feedkeys(' rnow', 'xt')
  call assert_equal('2 more comments in 1 file', s:CommentDlg()[-2])
  call feedkeys("\<Tab>\<CR>", 'xt')
  let want = ['Please address these review comments:', '',
        \ 'sub/b.txt:3', '> - line3', '> - line4', '> line5', 'why are', 'these gone?', '',
        \ 'sub/b.txt:6', '> line8', 'later', '',
        \ 'a.txt:2', '> two', 'now']
  call assert_equal(join(want, "\n"), avim#comment#Prompt(getcwd()))
  " a file that is not below the directory has its full name
  call assert_match("\n" .. getcwd() .. '/a.txt:2\n', avim#comment#Prompt('/nowhere'))

  " the file is opened again, its comments are there
  call avim#OpenFile('sub/b.txt')
  call assert_equal([3, 6], s:Commented())

  " an empty new comment does not count, the others are sent
  call WaitForAssert({-> assert_true(filereadable('got'))})
  call cursor(1, 1)
  call feedkeys(" r\<Tab>\<Tab>\<CR>", 'xt')
  call assert_false(avim#comment#IsOpen())
  call assert_equal(0, avim#comment#Total())
  call assert_equal('main', s:Panel())
  call assert_equal('terminal', &buftype)
  " a paste, and no Enter after it
  call WaitForAssert({-> assert_equal('^[[200~' .. join(want, '^J') .. '^[[201~',
        \ join(readfile('got'), '^J'))})
  call avim#OpenFile('sub/b.txt')
  call assert_equal([], s:Commented())

  " one that is left without any to send
  call feedkeys(" r\<Tab>\<Tab>\<CR>", 'xt')
  call assert_equal('Type a comment.', s:CommentDlg()[-2])
  call feedkeys("\<Esc>", 'xt')
endfunc

" Without an agent the comments are not lost.
func Test_avim_comment_no_agent()
  call s:SkipSmallScreen()
  unlet g:avim_harness
  call s:MakeRepo()
  call avim#Setup()
  call avim#OpenFile('a.txt')
  call feedkeys(" rtext\<Tab>\<Tab>\<CR>", 'xt')
  call assert_match('no agent is running, the comments are kept', execute('1messages'))
  call assert_equal([1, [1]], [avim#comment#Total(), s:Commented()])
  call assert_equal('a.txt', bufname())
  call assert_equal(join(['Please address this review comment:', '', 'a.txt:1', '> one', 'text'], "\n"),
        \ avim#comment#Prompt(getcwd()))
endfunc

" A comment stays with its line when the file changes, also when another
" program changes it, and with the file when that is renamed.
func Test_avim_comment_follows_line()
  call s:SkipSmallScreen()
  call s:MakeRepo()
  call writefile(['a', '}', 'b', '}', 'c', '}'], 'a.txt')
  call avim#Setup()
  call avim#OpenFile('a.txt')
  for lnum in [2, 4, 5]
    call cursor(lnum, 1)
    call feedkeys(' rcomment ' .. lnum .. "\<Tab>\<CR>", 'xt')
  endfor
  call assert_equal([2, 4, 5], s:Commented())

  " typed
  call feedkeys("ggOnew\<Esc>", 'xt')
  doautocmd TextChanged
  call assert_equal([3, 5, 6], s:Commented())
  call feedkeys('6Gcwchanged', 'xt')
  doautocmd TextChanged
  call assert_equal([3, 5, 6], s:Commented())
  write

  " by the agent: a line before the first "}", two after it
  call writefile(['new', 'x', 'a', '}', 'y', 'z', 'b', '}', 'changed', '}'], 'a.txt')
  call feedkeys(' r', 'xt')
  call assert_false(avim#comment#IsOpen())
  call assert_match('loaded again', execute('1messages'))
  call assert_equal([4, 8, 9], s:Commented())
  call cursor(8, 1)
  call feedkeys(' r', 'xt')
  call assert_equal('comment 4', s:CommentDlg()[3])
  call feedkeys("\<Esc>", 'xt')

  " while the tab is closed
  call feedkeys(' x', 'xt')
  call writefile(['a', '}', 'b', '}'], 'a.txt')
  call avim#OpenFile('a.txt')
  call assert_equal([2, 4, 4], s:Commented())
  " a line that is gone, and everything
  silent %delete
  doautocmd TextChanged
  call assert_equal([1, 1, 1], s:Commented())
  call assert_equal(3, avim#comment#Total())
  edit!

  call avim#comment#Rename(getcwd() .. '/a.txt', getcwd() .. '/z.txt')
  call assert_match('\nz.txt:', avim#comment#Prompt(getcwd()))
  call avim#comment#Forget(getcwd() .. '/z.txt')
  call assert_equal(0, avim#comment#Total())
endfunc

" The File Explorer is in the left panel too, <Space>f goes there.
func Test_avim_file_explorer()
  call s:MakeRepo()
  call mkdir('sub/deep', 'p')
  call writefile(['d'], 'sub/deep/d.txt')
  call writefile(['c'], 'sub/c.txt')
  call writefile(['h'], '.hidden')
  call avim#Setup()
  let panels = s:Panels()
  let diffbuf = winbufnr(panels.diff)
  call WaitForAssert({-> assert_match('Diff Explorer', join(s:DiffLines(), "\n"))})

  call win_gotoid(panels.diff)
  call feedkeys(' f', 'xt')
  call assert_equal(panels.diff, win_getid())
  call assert_notequal(diffbuf, winbufnr(panels.diff))
  call assert_equal('files', b:avim_view)
  call assert_equal('File Explorer', fnamemodify(bufname(), ':t'))
  call assert_false(&modifiable)
  " the branch is still at the bottom
  call assert_equal('%{%avim#BranchLine()%}%=', getwinvar(panels.diff, '&statusline'))

  " directories first, closed.  The ".git" directory is not shown.
  let lines = s:Tree()
  call assert_equal(' File Explorer (' .. fnamemodify(getcwd(), ':t') .. ')', lines[0])
  call assert_equal([
        \ '',
        \ ' ▸ sub',
        \ ' · .hidden',
        \ ' · a.txt'], lines[1 : ])
  let types = map(prop_list(3, {'bufnr': bufnr()}), {_, p -> p.type})
  call assert_equal(['AvimDirIcon', 'AvimSection'], filter(types, {_, t -> t != 'AvimSelected'}))
  let types = map(prop_list(5, {'bufnr': bufnr()}), {_, p -> p.type})
  call assert_equal(['AvimFileIcon', 'AvimName'], types)

  " open a directory: one level
  call cursor(3, 1)
  call feedkeys("\<CR>", 'xt')
  call assert_equal([
        \ ' ▾ sub',
        \ '  ▸ deep',
        \ '  · b.txt',
        \ '  · c.txt',
        \ ' · .hidden',
        \ ' · a.txt'], s:Tree()[2 : ])
  call assert_equal(3, line('.'))

  " the next level
  call cursor(4, 1)
  call feedkeys('l', 'xt')
  call assert_equal([
        \ ' ▾ sub',
        \ '  ▾ deep',
        \ '   · d.txt',
        \ '  · b.txt',
        \ '  · c.txt',
        \ ' · .hidden',
        \ ' · a.txt'], s:Tree()[2 : ])

  " a new file shows up
  call writefile(['n'], 'sub/new.txt')
  doautocmd FocusGained
  call assert_match('new.txt', join(getline(1, '$'), "\n"))

  " <CR> and <Space> open a file in a tab of the Main Panel
  call cursor(5, 1)
  call assert_match('d.txt', getline('.'))
  call feedkeys("\<CR>", 'xt')
  call assert_equal(panels.main, win_getid())
  call assert_equal('d.txt', fnamemodify(bufname(), ':t'))
  call assert_equal(['Agent', 'd.txt'], avim#TabLabels())
  call win_gotoid(panels.diff)
  call cursor(match(s:Tree(), ' a.txt$') + 1, 1)
  call feedkeys(' ', 'xt')
  call assert_equal('a.txt', fnamemodify(bufname(), ':t'))
  call assert_equal(['Agent', 'd.txt', 'a.txt'], avim#TabLabels())

  " back to the Diff Explorer, what is open stays open
  call win_gotoid(panels.diff)
  call feedkeys(' d', 'xt')
  call assert_equal(diffbuf, winbufnr(panels.diff))
  call assert_equal(panels.diff, win_getid())
  call feedkeys(' f', 'xt')
  call assert_notequal(diffbuf, winbufnr(panels.diff))
  call assert_match('deep', join(s:Tree(), "\n"))
  call assert_equal(match(s:Tree(), ' a.txt$') + 1, line('.'))

  " Tab goes to the next panel, whatever is in the left panel
  call feedkeys("\<Tab>", 'xt')
  call assert_equal(panels.main, win_getid())
  call feedkeys("\<Tab>", 'xt')
  call assert_equal(panels.term, win_getid())
  call feedkeys("\<Tab>", 'xt')
  call assert_equal(panels.diff, win_getid())
  call assert_equal('files', b:avim_view)

  " the buffer cannot be deleted, also not when it is not shown
  let filesbuf = bufnr()
  call feedkeys(' d', 'xt')
  call assert_fails('bwipe ' .. filesbuf, 'EA1')
  call assert_fails('bdelete ' .. diffbuf, 'EA1')
  call assert_true(bufexists(filesbuf))
endfunc

func Test_avim_file_explorer_without_repository()
  let dir = tempname()
  call mkdir(dir .. '/empty', 'p')
  exe 'cd ' .. fnameescape(dir)
  call writefile(['x'], 'x.txt')
  call avim#Setup()
  let panels = s:Panels()
  call win_gotoid(panels.diff)
  call feedkeys(' f', 'xt')
  call assert_match('x.txt', join(getline(1, '$'), "\n"))
  " an empty directory shows nothing below it
  call cursor(3, 1)
  call assert_equal(' ▸ empty', s:Tree()[2])
  call feedkeys('l', 'xt')
  call assert_equal(' ▾ empty', s:Tree()[2])
  call assert_equal(4, len(getline(1, '$')))
  call feedkeys('h', 'xt')
  call assert_equal(' ▸ empty', s:Tree()[2])
endfunc

func Test_avim_file_explorer_empty_directory()
  let dir = tempname()
  call mkdir(dir, 'p')
  exe 'cd ' .. fnameescape(dir)
  call avim#Setup()
  let panels = s:Panels()
  call win_gotoid(panels.diff)
  call feedkeys(' f', 'xt')
  call assert_match('(empty)', join(getline(1, '$'), "\n"))
endfunc

" <Esc> in the Built-In Terminal goes from Terminal-Job mode to Standard Mode,
" so that <Space> and <Tab> work for the panels again.
func Test_avim_escape_leaves_terminal_job_mode()
  call avim#Setup()
  let panels = s:Panels()
  let termbuf = winbufnr(panels.term)
  " Two <Tab>s from the Diff Explorer land in the terminal.  They are separate
  " so the first one can leave Terminal-Job mode before the second is typed.
  call win_gotoid(panels.diff)
  call feedkeys("\<Tab>", 'xt')
  call feedkeys("\<Tab>", 'xt')
  call assert_equal(panels.term, win_getid())
  call assert_match('normal', term_getstatus(termbuf))

  " "i" starts typing into the shell, <Space> would go there
  call feedkeys('i', 'xt')
  call assert_notmatch('normal', term_getstatus(termbuf))
  call feedkeys("\<Esc>", 'xt')
  call assert_match('normal', term_getstatus(termbuf))
  call assert_equal(panels.term, win_getid())

  " the keys for the panels work
  call feedkeys(' m', 'xt')
  call assert_equal(panels.main, win_getid())
  call win_gotoid(panels.term)
  call feedkeys('i', 'xt')
  call assert_notmatch('normal', term_getstatus(termbuf))
  call feedkeys("\<Esc>", 'xt')
  call feedkeys("\<Tab>", 'xt')
  call assert_equal(panels.diff, win_getid())

  " not in the Main Panel, an agent has its own use for <Esc>
  call assert_equal('', maparg('<Esc>', 't'))
  call win_gotoid(panels.term)
  call assert_notequal('', maparg('<Esc>', 't'))
endfunc

" Directories and files have their own icon, the icon of a directory shows
" whether it is open.  A directory has its own color.
func Test_avim_icons_and_colors()
  call s:MakeRepo()
  call writefile(['new'], 'sub/new.txt')
  call avim#Setup()
  let panels = s:Panels()
  call WaitForAssert({-> assert_match('sub', join(s:DiffLines(), "\n"))})

  " Nerd Font icons: a closed folder, an open folder, a file
  call assert_equal(' ' .. "\uf07b" .. ' sub', substitute(s:DiffLines()[2], ' \+\d\+ *$', '', ''))
  call win_gotoid(panels.diff)
  call cursor(3, 1)
  call feedkeys("\<CR>", 'xt')
  call assert_equal(' ' .. "\uf07c" .. ' sub', substitute(s:DiffLines()[2], ' \+\d\+ *$', '', ''))
  call assert_match('^  ' .. "\uf15c" .. ' ? new.txt *$', s:DiffLines()[3])
  " there are no lines in front of the names
  call assert_notmatch('[│├└─]', join(s:DiffLines(), ''))

  " what makes a directory different from a file is the color of its name and
  " of its icon
  let buf = winbufnr(panels.diff)
  let dirtypes = s:Types(buf, 3)
  let filetypes = s:Types(buf, 4)
  call assert_equal('AvimDirIcon', dirtypes[0])
  call assert_equal('AvimSection', dirtypes[1])
  call assert_equal('AvimFileIcon', filetypes[0])
  call assert_notequal(hlget('AvimDirIcon')[0].guifg, hlget('AvimFileIcon')[0].guifg)
  " the name of a directory is colored and bold, a file has the normal color
  call assert_equal('#8174d8', hlget('AvimSection')[0].guifg)
  call assert_equal('#8174d8', hlget('AvimDirIcon')[0].guifg)
  call assert_equal('104', hlget('AvimSection')[0].ctermfg)
  call assert_equal('Normal', hlget('AvimName')[0].linksto)
endfunc

" The icons that work in any font.
func Test_avim_icons_plain()
  call s:MakeRepo()
  call writefile(['new'], 'sub/new.txt')
  let g:avim_icons = 'plain'
  call avim#Setup()
  call WaitForAssert({-> assert_match('sub', join(s:DiffLines(), "\n"))})
  call assert_match('^ ▸ sub \+1 *$', s:DiffLines()[2])
  call assert_notmatch("[\uf000-\uf8ff]", join(s:DiffLines(), ''))
  call win_gotoid(s:Panels().diff)
  call cursor(3, 1)
  call feedkeys("\<CR>", 'xt')
  call assert_match('^ ▾ sub \+1 *$', s:DiffLines()[2])
  call assert_match('^    ? new.txt *$', s:DiffLines()[3])
endfunc

" The colors the compositor sends for the Standard Mode copy of a panel.
func Test_avim_panel_colors()
  new
  call setline(1, ['red and green', 'short'])
  " of the second line: one run goes past the end, one starts after it, and one
  " is not a run
  call avim#shadow#Paint(bufnr(), ['1,3,e06c75,,0;9,5,98c379,334455,5;',
        \ '3,99,ffffff,,0;40,4,ffffff,,0;junk;', '1,1,ffffff,,0;'])
  let first = prop_list(1)
  call assert_equal([[1, 3], [9, 5]], map(copy(first), '[v:val.col, v:val.length]'))
  call assert_equal([[3, 3]], map(prop_list(2), '[v:val.col, v:val.length]'))
  let red = hlget(first[0].type)[0]
  call assert_equal('#e06c75', red.guifg)
  call assert_false(has_key(red, 'guibg'), string(red))
  let green = hlget(first[1].type)[0]
  call assert_equal('#334455', green.guibg)
  call assert_equal(#{bold: v:true, underline: v:true}, green.gui)
  " without 'termguicolors'
  if str2nr(&t_Co) >= 256
    call assert_equal('168', red.ctermfg)
  endif

  " a color scheme clears the groups, they are defined again
  highlight clear
  call avim#shadow#Redefine()
  call assert_equal('#e06c75', hlget(first[0].type)[0].guifg)

  " Only the second line is painted, the first keeps its colors.  A line that
  " is not there does no harm.
  call avim#shadow#Paint(bufnr(), ['1,1,ffffff,,0;', '2,2,e06c75,,8;'], [1, 7])
  call assert_equal(first, prop_list(1))
  let second = prop_list(2)
  call assert_equal([[2, 2]], map(copy(second), '[v:val.col, v:val.length]'))
  call assert_equal(#{strikethrough: v:true}, hlget(second[0].type)[0].gui)

  " painting again takes the old colors away
  call avim#shadow#Paint(bufnr(), [''])
  call assert_equal([], prop_list(1))
  bwipe!
endfunc

" The line with the cursor lights up over the whole width, in the green of the
" ribbon.  When the cursor is in another panel it is dim.
func Test_avim_cursor_line_is_lit()
  call s:MakeRepo()
  call writefile(['one', 'TWO'], 'a.txt')
  call delete('sub/b.txt')
  call writefile(['new'], 'new.txt')
  call avim#Setup()
  let panels = s:Panels()
  let buf = winbufnr(panels.diff)
  call WaitForAssert({-> assert_match('new.txt', join(s:DiffLines(), "\n"))})
  call assert_equal(hlget('AvimRibbon')[0].guibg, hlget('AvimSelected')[0].guibg)

  " Which line is lit: the type of the property that covers the line
  func! s:Lit(buf)
    let found = {}
    for lnum in range(1, line('$', bufwinid(a:buf)))
      for p in prop_list(lnum, {'bufnr': a:buf})
        if p.type =~ '^AvimSelected'
          let found[lnum] = [p.type, p.col, p.length]
        endif
      endfor
    endfor
    return found
  endfunc

  " the cursor is in another panel: the line is dim
  let lit = s:Lit(buf)
  call assert_equal(1, len(lit))
  call assert_equal('AvimSelectedNC', lit[keys(lit)[0]][0])

  " in the panel: bright, and it follows the cursor
  call win_gotoid(panels.diff)
  call cursor(3, 1)
  doautocmd CursorMoved
  let lit = s:Lit(buf)
  call assert_equal(['3'], keys(lit))
  call assert_equal(['AvimSelected', 1, strlen(getline(3))], lit['3'])
  " over the whole width
  call assert_equal(winwidth(panels.diff), strdisplaywidth(getline(3)))
  call cursor(4, 1)
  doautocmd CursorMoved
  call assert_equal(['4'], keys(s:Lit(buf)))
  " also on the line that has no text
  call cursor(2, 1)
  doautocmd CursorMoved
  call assert_equal(['2'], keys(s:Lit(buf)))
  call assert_equal(winwidth(panels.diff), strdisplaywidth(getline(2)))

  " leaving the panel makes it dim, entering makes it bright
  call win_gotoid(panels.main)
  call assert_equal('AvimSelectedNC', s:Lit(buf)['2'][0])
  call win_gotoid(panels.diff)
  call assert_equal('AvimSelected', s:Lit(buf)['2'][0])

  " it is lit in the File Explorer too, and not in the other windows
  call feedkeys(' f', 'xt')
  let filesbuf = winbufnr(panels.diff)
  call assert_notequal(buf, filesbuf)
  call assert_equal(1, len(s:Lit(filesbuf)))
  call assert_equal(0, &cursorline)
  call assert_equal(0, getwinvar(panels.main, '&cursorline'))

  " still there after opening a directory
  call cursor(3, 1)
  call feedkeys("\<CR>", 'xt')
  let lit = s:Lit(winbufnr(panels.diff))
  call assert_equal(['3'], keys(lit))
  delfunc s:Lit
endfunc

" <Space>x closes the file that is shown in the Main Panel.
func Test_avim_close_tab()
  call s:MakeRepo()
  call writefile(['one', 'TWO'], 'a.txt')
  call writefile(['new'], 'new.txt')
  call avim#Setup()
  let panels = s:Panels()
  call avim#OpenFile('a.txt')
  call avim#OpenFile('new.txt')
  call avim#OpenFile('sub/b.txt')
  call assert_equal(['Agent', 'a.txt', 'new.txt', 'b.txt'], avim#TabLabels())
  call assert_equal(panels.main, win_getid())
  let nbufs = len(getbufinfo({'buflisted': 1}))

  " the tab goes, the one on its left is shown
  call feedkeys(' x', 'xt')
  call assert_equal(['Agent', 'a.txt', 'new.txt'], avim#TabLabels())
  call assert_equal('new.txt', fnamemodify(bufname(), ':t'))
  call assert_equal(panels.main, win_getid())
  call assert_equal(nbufs - 1, len(getbufinfo({'buflisted': 1})))
  let [_, active] = s:TabBar()
  call assert_equal('new.txt', active)

  call feedkeys(' x', 'xt')
  call assert_equal(['Agent', 'a.txt'], avim#TabLabels())
  call assert_equal('a.txt', fnamemodify(bufname(), ':t'))

  " a file with changes that are not written stays, a dialog asks about them
  call setline(1, 'changed')
  call feedkeys(' x', 'xt')
  call assert_equal(['Agent', 'a.txt +'], avim#TabLabels())
  call assert_equal('a.txt', fnamemodify(bufname(), ':t'))
  call assert_true(avim#close#IsOpen())
  call feedkeys("\<Esc>", 'xt')
  call assert_false(avim#close#IsOpen())
  write
  call feedkeys(' x', 'xt')
  call assert_equal(['Agent'], avim#TabLabels())
  call assert_equal('terminal', &buftype)
  call assert_equal(panels.main, win_getid())

  " the Agent is not a file, nothing is closed
  call feedkeys(' x', 'xt')
  call assert_equal(['Agent'], avim#TabLabels())
  call assert_equal(panels, s:Panels())
  call assert_equal(1, tabpagenr('$'))

  " opening the file again puts the tab at the end
  call avim#OpenFile('new.txt')
  call avim#OpenFile('a.txt')
  call assert_equal(['Agent', 'new.txt', 'a.txt'], avim#TabLabels())
  " "X" is the one of Vim
  call assert_equal('', maparg('X', 'n'))
  call setline(1, 'abc')
  call cursor(1, 3)
  call feedkeys('X', 'xt')
  call assert_equal('ac', getline(1))
  call assert_equal(['Agent', 'new.txt', 'a.txt +'], avim#TabLabels())
  undo
  write

  " In an explorer <Space> opens the file on the cursor line.  With "x" after
  " it nothing is opened, closed or changed.
  call win_gotoid(panels.diff)
  call WaitForAssert({-> assert_match('a\.txt', join(s:DiffLines(), "\n"))})
  call search('a\.txt')
  let text = getbufline('a.txt', 1, '$')
  for name in ['diff', 'term']
    call win_gotoid(panels[name])
    if name == 'term'
      call feedkeys("\<C-\>\<C-N>", 'xt')
    endif
    call feedkeys(' x', 'xt')
    call assert_equal(panels[name], win_getid())
    call assert_equal(['Agent', 'new.txt', 'a.txt'], avim#TabLabels())
    call assert_equal(text, getbufline('a.txt', 1, '$'))
  endfor
endfunc

" The label of the button with the focus in the dialog for unsaved changes.
func s:CloseFocus()
  let buf = winbufnr(avim#close#Popup())
  let line = getbufline(buf, 7)[0]
  let props = filter(prop_list(7, {'bufnr': buf}), {_, p -> p.type == 'AvimDlgBtnFocus'})
  return len(props) == 1 ? strpart(line, props[0].col - 1, props[0].length) : props
endfunc

" Closing a file with changes that are not written asks what to do with them.
func Test_avim_close_unsaved()
  call s:SkipSmallScreen()
  call s:MakeRepo()
  let save_ve = &t_ve
  let &t_ve = 'AVIM-CURSOR'
  call avim#Setup()
  call avim#OpenFile('sub/b.txt')
  call avim#OpenFile('a.txt')
  let nr = bufnr()

  " Without changes there is nothing to ask.  With them the dialog is over the
  " file, in the middle, with a shadow, and hides the cursor.
  call setline(1, 'changed')
  call feedkeys(' x', 'xt')
  call assert_true(avim#close#IsOpen())
  call assert_equal(['Close file', '', 'a.txt', '',
        \ 'You have unsaved changes. Keep them?', '',
        \ '   Save      Discard      Cancel'],
        \ map(getbufline(winbufnr(avim#close#Popup()), 1, '$'), {_, l -> trim(l, ' ', 2)}))
  let pos = popup_getpos(avim#close#Popup())
  call assert_equal(1, pos.visible)
  call assert_inrange(-1, 1, (&columns - pos.width) / 2 + 1 - pos.col)
  call assert_equal(2, len(popup_list()))
  call assert_equal('', &t_ve)

  " Save has the focus.  The keys go around, others do nothing.
  let seen = [s:CloseFocus()]
  for key in ["\<Tab>", "\<Right>", "\<Tab>", "\<S-Tab>", "\<Left>", 'd', ':', 'x']
    call feedkeys(key, 'xt')
    call add(seen, s:CloseFocus())
  endfor
  call assert_equal([' Save ', ' Discard ', ' Cancel ', ' Save ', ' Cancel ',
        \ ' Discard ', ' Discard ', ' Discard ', ' Discard '], seen)

  " Cancel, <Esc> and CTRL-C change nothing.
  call feedkeys("\<Tab>\<CR>", 'xt')
  for key in ["\<Esc>", "\<C-C>"]
    call assert_false(avim#close#IsOpen())
    call assert_equal([], popup_list())
    call assert_equal('AVIM-CURSOR', &t_ve)
    call assert_equal([nr, 1, 'changed'], [bufnr(), &modified, getline(1)])
    call assert_equal(['one', 'two'], readfile('a.txt'))
    call feedkeys(' x', 'xt')
    call assert_equal(' Save ', s:CloseFocus())
    call feedkeys(key, 'xt')
  endfor
  call assert_false(avim#close#IsOpen())
  call assert_equal(['Agent', 'b.txt', 'a.txt +'], avim#TabLabels())

  " Discard: closed and the file is what it was.
  call feedkeys(" x\<Tab>\<CR>", 'xt')
  call assert_equal(['Agent', 'b.txt'], avim#TabLabels())
  call assert_equal('b.txt', fnamemodify(bufname(), ':t'))
  call assert_false(bufloaded(nr))
  call assert_equal(['one', 'two'], readfile('a.txt'))

  " Save: written and closed.
  call avim#OpenFile('a.txt')
  call assert_equal(['one', 'two'], getline(1, '$'))
  call setline(1, 'changed')
  call feedkeys(' x ', 'xt')
  call assert_equal(['Agent', 'b.txt'], avim#TabLabels())
  call assert_equal(['changed', 'two'], readfile('a.txt'))
  call assert_equal([], popup_list())

  " What cannot be written stays open, with the message of ":write".
  call avim#OpenFile('a.txt')
  setlocal readonly
  call setline(1, 'again')
  call feedkeys(" x\<CR>", 'xt')
  call assert_match('E45:', execute('1messages'))
  call assert_equal(['Agent', 'b.txt', 'a.txt +'], avim#TabLabels())
  call assert_equal(['changed', 'two'], readfile('a.txt'))
  call feedkeys(" x\<Tab>\<CR>", 'xt')
  hide enew
  call setline(1, 'new')
  call feedkeys(' x', 'xt')
  call assert_equal('[No Name]', getbufline(winbufnr(avim#close#Popup()), 3)[0])
  call feedkeys("\<CR>", 'xt')
  call assert_match('E32:', execute('1messages'))
  call assert_equal([1, 'new'], [&modified, getline(1)])
  call feedkeys(" x\<Tab>\<CR>", 'xt')
  call assert_equal(['Agent', 'b.txt'], avim#TabLabels())

  " An answer is only used for the file that it was about.
  call setline(1, 'other')
  call avim#CloseTab('discard', nr)
  call assert_equal(['Agent', 'b.txt +'], avim#TabLabels())
  call assert_equal('other', getline(1))
  let &t_ve = save_ve
endfunc

" The lines of the dialog that asks for a file name.
func s:NameDlg()
  return map(getbufline(winbufnr(avim#close#Popup()), 1, '$'), {_, l -> trim(l, ' ', 2)})
endfunc

" The button with the focus in the dialog for a name, and whether the cursor is
" in the name.
func s:NameFocus()
  let buf = winbufnr(avim#close#Popup())
  let line = getbufline(buf, 7)[0]
  let lit = filter(prop_list(7, {'bufnr': buf}), {_, p -> p.type == 'AvimDlgBtnFocus'})
  let cursor = filter(prop_list(4, {'bufnr': buf}), {_, p -> p.type == 'AvimDlgCursor'})
  return [empty(lit) ? '' : strpart(line, lit[0].col - 1, lit[0].length), len(cursor)]
endfunc

" <Space>n makes a new file, in a tab of its own, in Standard Mode.  While it is
" empty it is closed without a question.
func Test_avim_new_file()
  call s:SkipSmallScreen()
  call s:MakeRepo()
  call avim#Setup()
  let panels = s:Panels()

  " From any panel.
  for name in ['main', 'diff', 'term']
    call win_gotoid(panels[name])
    if name != 'diff'
      call feedkeys("\<C-\>\<C-N>", 'xt')
    endif
    call feedkeys(' n', 'xt')
    call assert_equal([panels.main, 'n'], [win_getid(), mode()], name)
    call assert_equal(['', '', 1], [bufname(), &buftype, &number])
    call assert_equal([''], getline(1, '$'))
    call assert_equal(['Agent', 'Untitled'], avim#TabLabels())
    call assert_equal('Untitled', s:TabBar()[1])

    call feedkeys(' x', 'xt')
    call assert_false(avim#close#IsOpen())
    call assert_equal(['Agent'], avim#TabLabels())
  endfor

  " Each one is a tab of its own, also while the one before is empty.
  call feedkeys(' n n', 'xt')
  call assert_equal(['Agent', 'Untitled', 'Untitled'], avim#TabLabels())

  " Text that was typed and removed again is no text.
  call feedkeys("iabc\<Esc>0D", 'xt')
  call assert_equal(1, &modified)
  call feedkeys(' x', 'xt')
  call assert_false(avim#close#IsOpen())
  call assert_equal(['Agent', 'Untitled'], avim#TabLabels())

  " An empty line more is text.  Also when 'modified' is reset.
  call setline(1, ['', ''])
  set nomodified
  call feedkeys(' x', 'xt')
  call assert_true(avim#close#IsOpen())
  call assert_equal(['Close file', '', 'Untitled'], s:NameDlg()[0:2])

  " Discard
  call feedkeys("\<Tab>\<CR>", 'xt')
  call assert_equal(['Agent'], avim#TabLabels())

  " A file that is opened takes the place of an empty new one, as in Vim.  It is
  " an ordinary file then.
  call feedkeys(' n', 'xt')
  call avim#OpenFile('a.txt')
  call assert_equal(['Agent', 'a.txt'], avim#TabLabels())
  call assert_equal(0, get(b:, 'avim_untitled', 0))
endfunc

" Save for a new file asks for its name.  <Esc> goes back.
func Test_avim_new_file_save()
  call s:SkipSmallScreen()
  call s:MakeRepo()
  call writefile(['old'], 'old.txt')
  call writefile(['locked'], 'locked.txt')
  call setfperm('locked.txt', 'r--r--r--')
  call avim#Setup()
  call feedkeys("\<C-\>\<C-N>", 'xt')
  call feedkeys(' n', 'xt')
  call setline(1, 'hello')

  call feedkeys(" x\<CR>", 'xt')
  call assert_true(avim#close#IsOpen())
  call assert_equal(['Save Untitled', '', 'File name', '', '', '',
        \ '   Save      Cancel'],
        \ map(s:NameDlg(), {i, l -> i == 6 ? '   ' .. trim(l) : l}))
  " The cursor is in the name, no button has the focus.
  call assert_equal(['', 1], s:NameFocus())

  " The keys edit the name.
  call feedkeys("sup/c.tx\<Home>\<Del>\<Del>\<Del>sux\<BS>b\<End>t", 'xt')
  call assert_equal('sub/c.txt', s:NameDlg()[3])

  " Back to the question about the changes, nothing is written.
  call feedkeys("\<Esc>", 'xt')
  call assert_equal('Close file', s:NameDlg()[0])
  call assert_equal(' Save ', s:CloseFocus())
  call feedkeys("\<CR>", 'xt')
  call assert_equal(['Save Untitled', '', 'File name', ''], s:NameDlg()[0:3])
  " CTRL-C closes the dialog and leaves the file as it is.
  call feedkeys("\<C-C>", 'xt')
  call assert_false(avim#close#IsOpen())
  call assert_equal([], popup_list())
  call assert_equal(['Agent', 'Untitled +'], avim#TabLabels())
  call feedkeys(" x\<CR>sub/c.txt", 'xt')
  call assert_false(filereadable('sub/c.txt'))

  " <Tab> and the arrows go around the name and the buttons.  Other keys do not
  " change the name there.
  let seen = []
  for key in ["\<Tab>", "\<Tab>", "\<Tab>", "\<S-Tab>", "\<Up>", "\<Up>",
        \ "\<Down>", "\<Right>", "\<Right>", "\<Left>", 'z', "\<BS>"]
    call feedkeys(key, 'xt')
    call add(seen, s:NameFocus())
  endfor
  call assert_equal([[' Save ', 0], [' Cancel ', 0], ['', 1], [' Cancel ', 0],
        \ [' Save ', 0], ['', 1], [' Save ', 0], [' Cancel ', 0], [' Save ', 0],
        \ [' Cancel ', 0], [' Cancel ', 0], [' Cancel ', 0]], seen)
  call assert_equal('sub/c.txt', s:NameDlg()[3])

  " Cancel goes back, with <CR> or <Space>, nothing is written.
  for key in ["\<CR>", ' ']
    call feedkeys(key, 'xt')
    call assert_equal('Close file', s:NameDlg()[0], key)
    call assert_false(filereadable('sub/c.txt'))
    call feedkeys("\<CR>\<S-Tab>", 'xt')
  endfor
  call feedkeys("\<Tab>", 'xt')

  " No name
  call feedkeys("  \<CR>", 'xt')
  call assert_equal('Type a file name.', s:NameDlg()[4])
  call feedkeys("\<C-U>", 'xt')

  " What cannot be written is said in the dialog, and it stays a new file.
  for [name, message] in [['nodir/c.txt', 'E212:'], ['sub', 'E17:'],
        \ ['locked.txt', 'File exists and cannot be written.']]
    call feedkeys("\<C-U>" .. name .. "\<CR>", 'xt')
    call assert_true(avim#close#IsOpen(), name)
    call assert_match(message, s:NameDlg()[4])
    call assert_equal(name, s:NameDlg()[3])
    call assert_equal(['', 1, ''], [bufname(), &modified, &filetype])
    call assert_equal(['Agent', 'Untitled +'], avim#TabLabels())
  endfor
  call assert_equal(['locked'], readfile('locked.txt'))

  " A file that is there is only replaced when asked twice.
  call feedkeys("\<C-U>old.txt\<CR>", 'xt')
  call assert_match('File exists', s:NameDlg()[4])
  call assert_equal(['old'], readfile('old.txt'))
  " Another name is another question.
  call feedkeys("\<C-U>a.txt\<CR>", 'xt')
  call assert_match('File exists', s:NameDlg()[4])
  call assert_equal(['one', 'two'], readfile('a.txt'))

  " Written under a path from the current directory, and closed.
  call feedkeys("\<C-U>sub/c.txt\<CR>", 'xt')
  call assert_false(avim#close#IsOpen())
  call assert_equal([], popup_list())
  call assert_equal(['hello'], readfile('sub/c.txt'))
  call assert_equal(['Agent'], avim#TabLabels())

  " The Save button writes too.
  call feedkeys(' n', 'xt')
  call setline(1, 'button')
  call feedkeys(" x\<CR>button.txt\<Tab> ", 'xt')
  call assert_false(avim#close#IsOpen())
  call assert_equal(['button'], readfile('button.txt'))

  " Replace, with an absolute path and special characters in the name.
  let other = tempname() .. ' %#.txt'
  call writefile(['there'], other)
  call feedkeys(' n', 'xt')
  call setline(1, 'again')
  call feedkeys(" x\<CR>" .. other .. "\<CR>", 'xt')
  call assert_equal(['there'], readfile(other))
  call feedkeys("\<CR>", 'xt')
  call assert_equal(['again'], readfile(other))
  call assert_equal(['Agent'], avim#TabLabels())
  call delete(other)
endfunc

" <Space>s writes the file and keeps it open.
func Test_avim_save()
  call s:MakeRepo()
  call avim#Setup()
  let panels = s:Panels()
  call avim#OpenFile('a.txt')
  let nr = bufnr()
  call setline(1, 'changed')
  call feedkeys(' s', 'xt')
  call assert_equal([nr, 0, panels.main], [bufnr(), &modified, win_getid()])
  call assert_equal(['changed', 'two'], readfile('a.txt'))
  call assert_equal(['Agent', 'a.txt'], avim#TabLabels())

  " What cannot be written keeps its changes, with the message of ":write".
  setlocal readonly
  call setline(1, 'again')
  call feedkeys(' s', 'xt')
  call assert_match('^E45:', execute('1messages')->trim())
  call assert_equal([1, 'again'], [&modified, getline(1)])
  call assert_equal(['changed', 'two'], readfile('a.txt'))
  setlocal noreadonly

  " In another panel nothing is written, opened or changed.
  for name in ['diff', 'term']
    call win_gotoid(panels[name])
    if name == 'term'
      call feedkeys("\<C-\>\<C-N>", 'xt')
    endif
    messages clear
    call feedkeys(' s', 'xt')
    call assert_match('no file here to save', execute('messages'), name)
    call assert_equal(panels[name], win_getid())
    call assert_equal(['Agent', 'a.txt +'], avim#TabLabels())
    call assert_equal(['changed', 'two'], readfile('a.txt'))
  endfor
  call setbufvar(nr, '&modified', 0)
endfunc

" <Space>s for a new file asks for its name, the file stays open under it.
func Test_avim_save_new_file()
  call s:SkipSmallScreen()
  " Load what detects the file type now, 'runtimepath' is relative.
  filetype on
  new Xload.c
  call assert_equal('c', &filetype)
  bwipe!
  call s:MakeRepo()
  call avim#Setup()
  call feedkeys("\<C-\>\<C-N>", 'xt')
  call feedkeys(' n', 'xt')
  let nr = bufnr()
  call setline(1, 'int x;')

  " <Esc> and Cancel close the dialog, there is no question to go back to.
  for key in ["\<Esc>", "\<S-Tab>\<CR>"]
    call feedkeys(' s', 'xt')
    call assert_equal(['Save Untitled', '', 'File name', ''], s:NameDlg()[0:3])
    call feedkeys(key, 'xt')
    call assert_false(avim#close#IsOpen())
    call assert_equal([], popup_list())
    call assert_equal([nr, '', 1], [bufnr(), bufname(), &modified])
  endfor

  " A file that is there is only replaced when asked twice.
  call feedkeys(" sa.txt\<CR>", 'xt')
  call assert_match('File exists', s:NameDlg()[4])
  call assert_equal(['one', 'two'], readfile('a.txt'))

  call feedkeys("\<C-U>sub/c.c\<CR>", 'xt')
  call assert_false(avim#close#IsOpen())
  call assert_equal(['int x;'], readfile('sub/c.c'))
  call assert_equal([nr, 'c.c', 0], [bufnr(), expand('%:t'), &modified])
  call assert_equal(['Agent', 'c.c'], avim#TabLabels())
  call assert_equal('c', &filetype)

  " It has a name now, there is no question the next time.
  call setline(1, 'int y;')
  call feedkeys(' s', 'xt')
  call assert_false(avim#close#IsOpen())
  call assert_equal(['int y;'], readfile('sub/c.c'))

  " Also without text.
  call feedkeys(' n', 'xt')
  call feedkeys(" sempty.txt\<CR>", 'xt')
  call assert_equal([], readfile('empty.txt'))
  call assert_equal(['Agent', 'c.c', 'empty.txt'], avim#TabLabels())
  filetype off
endfunc

" <Space>q asks for the name of every new file with text, when saving.
func Test_avim_new_file_quit()
  call s:SkipSmallScreen()
  call s:MakeRepo()
  call avim#Setup()
  call feedkeys("\<C-\>\<C-N>", 'xt')

  " An empty new file is nothing to save.
  call feedkeys(' n', 'xt')
  call feedkeys("ix\<Esc>0D", 'xt')
  call feedkeys(' q', 'xt')
  call assert_equal('Quit aVim?', s:NameDlg()[0])
  call feedkeys("\<Esc>", 'xt')

  call setline(1, 'first')
  call feedkeys(' n', 'xt')
  call setline(1, 'second')
  call avim#OpenFile('a.txt')
  call setline(1, 'changed')
  call avim#OpenFile('sub/b.txt')
  setlocal readonly
  call setline(1, 'changed')

  call feedkeys(' q', 'xt')
  call assert_equal('Untitled, Untitled, a.txt, b.txt', s:NameDlg()[2])
  call feedkeys("\<CR>", 'xt')
  call assert_equal('Save Untitled', s:NameDlg()[0])
  call assert_equal(['first'], getline(1, '$'))
  " Back, and no file was written yet.
  call feedkeys("\<Esc>", 'xt')
  call assert_equal('Quit aVim', s:NameDlg()[0])
  call assert_equal(['one', 'two'], readfile('a.txt'))

  call feedkeys("\<CR>one.txt\<CR>", 'xt')
  call assert_equal(['first'], readfile('one.txt'))
  call assert_equal('Save Untitled', s:NameDlg()[0])
  call assert_equal(['second'], getline(1, '$'))
  " The last one, then the others are written.  b.txt cannot be, so aVim stays.
  call feedkeys("two.txt\<CR>", 'xt')
  call assert_equal(['second'], readfile('two.txt'))
  call assert_equal(['changed', 'two'], readfile('a.txt'))
  call assert_match('not saved: b.txt (E45:', execute('1messages'))
  call assert_false(avim#close#IsOpen())
  call assert_equal(['Agent', 'one.txt', 'two.txt', 'a.txt', 'b.txt +'],
        \ avim#TabLabels())
endfunc

" The line of "name" in the File Explorer, with the cursor on it.
func s:OnFile(name)
  call avim#GotoView('files')
  call assert_true(search('\<' .. a:name) > 0, a:name)
endfunc

" <Space><Del> in the File Explorer deletes a file, after asking.
func Test_avim_delete_file()
  call s:SkipSmallScreen()
  call s:MakeRepo()
  call writefile(['gone'], 'gone.txt')
  call writefile(['kept'], 'kept.txt')
  call avim#Setup()
  call feedkeys("\<C-\>\<C-N>", 'xt')

  " The dialog, Cancel has the focus.  Cancel and <Esc> delete nothing.
  for key in ["\<CR>", "\<Esc>", ' ', "\<Tab>\<Tab>\<CR>"]
    call s:OnFile('gone.txt')
    call feedkeys(" \<Del>", 'xt')
    call assert_true(avim#close#IsOpen())
    call assert_equal(['This file is about to be deleted', '', 'gone.txt', '',
          \ '   Delete      Cancel'],
          \ map(s:NameDlg(), {i, l -> i == 4 ? '   ' .. trim(l) : l}))
    call feedkeys(key, 'xt')
    call assert_false(avim#close#IsOpen(), keytrans(key))
    call assert_true(filereadable('gone.txt'))
  endfor

  " Delete removes it, also from the tabs and the explorers.
  call avim#OpenFile('kept.txt')
  call avim#OpenFile('gone.txt')
  call s:OnFile('gone.txt')
  call feedkeys(" \<Del>\<Tab>\<CR>", 'xt')
  call assert_false(filereadable('gone.txt'))
  call assert_equal(['Agent', 'kept.txt'], avim#TabLabels())
  call assert_equal(s:Panels().diff, win_getid())
  call assert_equal(-1, match(s:DiffLines(), 'gone\.txt'))

  " A tab with changes that are not written stays.
  call avim#OpenFile('kept.txt')
  call setline(1, 'changed')
  call s:OnFile('kept.txt')
  call feedkeys(" \<kDel>\<Left>\<CR>", 'xt')
  call assert_false(filereadable('kept.txt'))
  call assert_equal(['Agent', 'kept.txt +'], avim#TabLabels())

  " <Space><BS> is for the "delete" key of a Mac keyboard, only there.
  call writefile(['mac'], 'mac.txt')
  call avim#GotoView('diff')
  call s:OnFile('a.txt')
  if has('mac')
    call assert_match('AskDelete', maparg('<Space><BS>', 'n'))
    call feedkeys(" \<BS>", 'xt')
    call assert_equal('a.txt', s:NameDlg()[2])
    call feedkeys("\<Esc>", 'xt')
    call avim#GotoView('diff')
    call assert_equal('<Nop>', maparg('<Space><BS>', 'n'))
  else
    call assert_equal('', maparg('<Space><BS>', 'n'))
    call avim#GotoView('diff')
    call assert_equal('', maparg('<Space><BS>', 'n'))
  endif

  " Not on the title.
  call cursor(1, 1)
  call feedkeys(" \<Del>", 'xt')
  call assert_false(avim#close#IsOpen())

  " A file in a directory, and one that is gone already.
  call s:OnFile('sub')
  call feedkeys("l", 'xt')
  call s:OnFile('b.txt')
  call feedkeys(" \<Del>", 'xt')
  call delete('sub/b.txt')
  call feedkeys("\<Tab>\<CR>", 'xt')
  call assert_match('cannot delete .*b\.txt', execute('1messages'))

  " The Diff Explorer does nothing with the keys.
  call avim#GotoView('diff')
  call WaitForAssert({-> assert_match('a\.txt\|kept\.txt', join(s:DiffLines(), "\n"))})
  call search('kept\.txt')
  let tabs = avim#TabLabels()
  call feedkeys(" \<Del>", 'xt')
  call assert_false(avim#close#IsOpen())
  call assert_equal([s:Panels().diff, tabs], [win_getid(), avim#TabLabels()])

  " In a file it is what it is in Vim.
  call avim#OpenFile('a.txt')
  call cursor(1, 1)
  call feedkeys(" \<Del>", 'xt')
  call assert_false(avim#close#IsOpen())
  call assert_equal('oe', getline(1))
  call assert_true(filereadable('a.txt'))
  undo
endfunc

" The lines of the dialog for deleting, without the buttons.
func s:DeleteDlg()
  let lines = s:NameDlg()
  call assert_match('^ \+Delete      Cancel$', lines[-1])
  call assert_equal(len(lines), popup_getpos(avim#close#Popup()).core_height)
  return lines[: -3]
endfunc

" <Space><Del> in the File Explorer deletes a directory with all that is in it.
func Test_avim_delete_directory()
  call s:SkipSmallScreen()
  call s:MakeRepo()
  call mkdir('top/gone/deep/.git', 'p')
  call mkdir('top/gone2')
  call mkdir('outside')
  for name in ['top/gone/x.txt', 'top/gone/y.txt', 'top/gone/deep/z.txt',
        \ 'top/gone/lost.txt', 'top/gone2/kept.txt', 'outside/o.txt']
    call writefile(['text'], name)
  endfor
  call writefile(['ref'], 'top/gone/deep/.git/HEAD')
  call system('ln -s ../../outside top/gone/link')
  let save_dir = &directory
  set directory=. swapfile
  let root = getcwd()
  try
    call avim#Setup()
    for name in ['top/gone/lost.txt', 'top/gone2/kept.txt', 'top/gone/x.txt',
          \ 'top/gone/deep/z.txt', 'top/gone/y.txt']
      call avim#OpenFile(root .. '/' .. name)
    endfor
    " a comment on a file in it, and on one that stays
    call feedkeys(" rlost\<Tab>\<CR>", 'xt')
    call avim#OpenFile(root .. '/top/gone2/kept.txt')
    call feedkeys(" rkept\<Tab>\<CR>", 'xt')
    call avim#OpenFile(root .. '/top/gone/y.txt')
    call assert_equal(2, avim#comment#Total())
    " its only copy is in the tab
    let lost = bufnr('lost.txt$')
    call delete('top/gone/lost.txt')

    call s:OnFile('top')
    call feedkeys("l", 'xt')
    call s:OnFile('gone ')
    call feedkeys("l", 'xt')
    call s:OnFile('gone ')

    " not with changes, these could not be written any more
    call setbufline('z.txt$', 1, 'changed')
    call feedkeys(" \<Del>", 'xt')
    call assert_false(avim#close#IsOpen())
    call assert_match('write the changes in top/gone/deep/z.txt before deleting top/gone$',
          \ execute('1messages'))
    call win_execute(s:Panels().main, 'buffer z.txt | write | buffer y.txt')

    " Cancel has the focus.  The swap files are files too.
    for key in ["\<CR>", "\<Esc>", ' ', 'y', "\<Tab>\<Tab>\<CR>"]
      call feedkeys(" \<Del>", 'xt')
      let dlg = s:DeleteDlg()
      call assert_equal(['This directory will be deleted', '', 'gone', ''], dlg[:3])
      call assert_match('^\d files in it will be lost\.$', dlg[4])
      call assert_equal(['A git repository in it will be lost.'], dlg[5:])
      call feedkeys(key, 'xt')
      if key == 'y'
        call assert_true(avim#close#IsOpen())
        call feedkeys("\<Esc>", 'xt')
      endif
      call assert_false(avim#close#IsOpen())
      call assert_true(filereadable('top/gone/deep/z.txt'))
    endfor

    messages clear
    let start = reltime()
    call feedkeys(" \<Del>\<Tab>\<CR>", 'xt')
    call assert_true(reltimefloat(reltime(start)) < 0.9)
    call assert_notmatch('E\d', execute('messages'))
    call assert_equal(['gone2'], readdir('top'))

    " what a link in it links to is still there
    call assert_equal(['text'], readfile('outside/o.txt'))

    " the tabs of these files are closed, the nearest on the left is shown
    call assert_equal(['Agent', 'lost.txt', 'kept.txt'], avim#TabLabels())
    call assert_equal(bufnr('kept.txt$'), winbufnr(s:Panels().main))
    call assert_equal(['text'], getbufline(lost, 1, '$'))
    call assert_equal(s:Panels().diff, win_getid())
    call assert_equal(1, avim#comment#Total())
    call assert_match('kept', avim#comment#Prompt(root))
    call assert_equal(0, search('\<gone ', 'nw'))

    " a new one with the name is closed, and can be empty
    call mkdir('top/gone')
    call avim#RedrawFiles()
    call s:OnFile('gone ')
    call feedkeys(" \<Del>", 'xt')
    call assert_equal(['There are no files in it.'], s:DeleteDlg()[4:])
    call feedkeys("\<Esc>", 'xt')
    call writefile([], 'top/gone/one.txt')
    call feedkeys(" \<Del>", 'xt')
    call assert_equal(['1 file in it will be lost.'], s:DeleteDlg()[4:])
    call feedkeys("\<Esc>", 'xt')
    call avim#RedrawFiles()
    call assert_equal(0, search('one\.txt', 'nw'))

    " many files are not all counted
    for i in range(1001)
      call writefile([], 'top/gone/' .. i)
    endfor
    call feedkeys(" \<Del>", 'xt')
    call assert_equal(['More than 1000 files will be lost.'], s:DeleteDlg()[4:])
    call feedkeys("\<Tab>\<CR>", 'xt')
    call assert_equal(['gone2'], readdir('top'))

    " only a link is deleted, not the directory it links to
    call system('ln -s outside link')
    call avim#RedrawFiles()
    call s:OnFile('link')
    call feedkeys(" \<Del>", 'xt')
    call assert_equal(['This link is about to be deleted', '', 'link', '',
          \ 'The directory it links to stays.'], s:DeleteDlg())
    call feedkeys("\<Tab>\<CR>", 'xt')
    call assert_equal('', getftype('link'))
    call assert_equal(['text'], readfile('outside/o.txt'))
  finally
    let &directory = save_dir
    set swapfile&
  endtry
endfunc

" What cannot be deleted stays, with its tab, its comment and its swap file.
func Test_avim_delete_directory_fails()
  CheckNotRoot
  call s:SkipSmallScreen()
  call s:MakeRepo()
  call mkdir('top/locked', 'p')
  call writefile(['a'], 'top/free.txt')
  call writefile(['b'], 'top/locked/held.txt')
  let root = getcwd()
  try
    call avim#Setup()
    call avim#OpenFile(root .. '/top/locked/held.txt')
    let held = bufnr()
    let swap = &l:swapfile
    call feedkeys(" rnote\<Tab>\<CR>", 'xt')
    call avim#OpenFile(root .. '/top/free.txt')
    call s:OnFile('top')
    call setfperm('top/locked', 'r-xr-xr-x')
    call feedkeys(" \<Del>\<Tab>\<CR>", 'xt')
    call assert_match('cannot delete all of .*/top$', execute('1messages'))
    call assert_equal(['b'], readfile('top/locked/held.txt'))
    call assert_equal(['Agent', 'held.txt'], avim#TabLabels())
    call assert_equal(held, winbufnr(s:Panels().main))
    call assert_equal(swap, getbufvar(held, '&swapfile'))
    call assert_equal(1, avim#comment#Total())
  finally
    call setfperm(root .. '/top/locked', 'rwxr-xr-x')
  endtry
endfunc

" <Space>q asks before it quits, also when there is nothing to save.  Yes is in
" test_avim_session.vim.
func Test_avim_quit_confirm()
  call s:SkipSmallScreen()
  call s:MakeRepo()
  call avim#Setup()
  let panels = s:Panels()
  call avim#OpenFile('a.txt')
  for key in ['n', 'N', "\<Esc>", "\<C-C>", "\<Tab>\<CR>", "\<Left> ", "\<Right>\<CR>"]
    call feedkeys(' q', 'xt')
    call assert_true(avim#close#IsOpen())
    let buf = winbufnr(avim#close#Popup())
    let text = getbufline(buf, 1, '$')
    call assert_equal(['Quit aVim?', ''], text[0:1])
    call assert_match('^ \+ Yes      No \+$', text[2])
    call assert_equal(3, len(text))
    call assert_equal(3, popup_getpos(avim#close#Popup()).core_height)
    " Yes has the focus.
    let props = filter(prop_list(3, {'bufnr': buf}), {_, p -> p.type == 'AvimDlgBtnFocus'})
    call assert_equal([' Yes '], map(props, {_, p -> strpart(text[2], p.col - 1, p.length)}))
    call feedkeys(key, 'xt')
    call assert_false(avim#close#IsOpen(), key)
    call assert_equal([], popup_list())
    call assert_equal([panels.main, 'a.txt'], [win_getid(), bufname()])
  endfor

  " "y" and "n" are only for this question, not for the one about changes.
  call setline(1, 'changed')
  call feedkeys(' qyn', 'xt')
  call assert_true(avim#close#IsOpen())
  call assert_equal(7, popup_getpos(avim#close#Popup()).core_height)
  call feedkeys("\<Esc>", 'xt')
endfunc

" <Space>q asks about the changes that are not written before it quits.  This has
" the answers after which aVim stays, the others are in test_avim_session.vim.
" Quitting tells about comments that were not sent, only when there are any.
func Test_avim_quit_comments()
  call s:SkipSmallScreen()
  call s:MakeRepo()
  call avim#Setup()
  call avim#OpenFile('a.txt')
  call feedkeys(" rtext\<Tab>\<CR>", 'xt')
  call assert_equal(1, avim#comment#Total())

  " No has the focus
  call feedkeys(' q', 'xt')
  call assert_equal(['Quit aVim?', '', '1 review comment for the agent',
        \ 'is not sent and will be lost.', '', 'Yes      No'],
        \ map(s:NameDlg(), {_, l -> trim(l)}))
  call assert_equal(6, popup_getpos(avim#close#Popup()).core_height)
  call feedkeys("\<CR>", 'xt')
  call assert_false(avim#close#IsOpen())

  " in another file, with changes that are not written: Cancel has the focus
  call avim#OpenFile('sub/b.txt')
  call feedkeys(" rtext\<Tab>\<CR>", 'xt')
  call setline(1, 'changed')
  call feedkeys(' q', 'xt')
  call assert_equal(['Quit aVim', '', 'b.txt', '', 'You have unsaved changes. Keep them?', '',
        \ '2 review comments for the agent', 'are not sent and will be lost.', '',
        \ 'Save      Discard      Cancel'], map(s:NameDlg(), {_, l -> trim(l)}))
  call feedkeys("\<CR>", 'xt')
  call assert_false(avim#close#IsOpen())
  call assert_true(&modified)

  " closing the file keeps them, there is no warning
  call feedkeys(' x', 'xt')
  call assert_notmatch('comment', join(s:NameDlg()))
  call feedkeys("\<Esc>", 'xt')
  call assert_equal(2, avim#comment#Total())
  silent undo

  " it does not quit when it cannot ask
  let save_lines = &lines
  let &lines = 10
  call feedkeys(' q', 'xt')
  let &lines = save_lines
  call assert_false(avim#close#IsOpen())
  call assert_match('comments that are not sent', execute('1messages'))

  " without comments it is the question it was
  call avim#comment#Clear()
  call feedkeys(' q', 'xt')
  call assert_equal(['Quit aVim?', '', 'Yes      No'], map(s:NameDlg(), {_, l -> trim(l)}))
  call feedkeys("\<Esc>", 'xt')
endfunc

func Test_avim_quit_unsaved()
  call s:SkipSmallScreen()
  call s:MakeRepo()
  call avim#Setup()
  let panels = s:Panels()
  call avim#OpenFile('a.txt')
  call setline(1, 'changed')
  call avim#OpenFile('sub/b.txt')
  setlocal readonly
  call setline(1, 'changed')

  " In every panel, and for files that are not shown.
  for name in ['main', 'diff', 'term']
    call win_gotoid(panels[name])
    if name == 'term'
      call feedkeys("\<C-\>\<C-N>", 'xt')
    endif
    call feedkeys(' q', 'xt')
    call assert_true(avim#close#IsOpen(), name)
    let text = getbufline(winbufnr(avim#close#Popup()), 1, '$')
    call assert_equal(['Quit aVim', '', 'a.txt, b.txt', '',
          \ 'You have unsaved changes. Keep them?', ''], text[0:5])
    " Cancel and <Esc>
    call feedkeys(name == 'diff' ? "\<S-Tab>\<CR>" : "\<Esc>", 'xt')
    call assert_false(avim#close#IsOpen())
    call assert_equal(panels[name], win_getid())
    call assert_equal(['Agent', 'a.txt +', 'b.txt +'], avim#TabLabels())
    call assert_equal(['one', 'two'], readfile('a.txt'))
  endfor

  " Save writes what can be written.  Not all of it can, so it does not quit.
  call feedkeys(" q\<CR>", 'xt')
  call assert_match('not saved: b.txt (E45:', execute('1messages'))
  call assert_equal(['Agent', 'a.txt', 'b.txt +'], avim#TabLabels())
  call assert_equal(['changed', 'two'], readfile('a.txt'))
  call assert_equal(['bee'], readfile('sub/b.txt'))

  " Names that do not fit are counted.
  call avim#OpenFile('a-file-with-a-name-that-is-long.txt')
  call setline(1, 'new')
  call feedkeys(' q', 'xt')
  call assert_equal(['2 files'], getbufline(winbufnr(avim#close#Popup()), 3))
  call feedkeys("\<Esc>", 'xt')
  call assert_equal([], popup_list())
endfunc

" The lines of the Commit Dialog, without the spaces at the end.
func s:Dlg()
  return map(getbufline(winbufnr(avim#commit#Popup()), 1, '$'), {_, l -> trim(l, " \t", 2)})
endfunc

" The types of the text properties of line "lnum" (1 is the first) of the
" dialog.
func s:DlgTypes(lnum)
  return map(prop_list(a:lnum, {'bufnr': winbufnr(avim#commit#Popup())}), {_, p -> p.type})
endfunc

func s:SkipSmallScreen()
  if &columns < 60 || &lines < 30
    throw 'Skipped: the screen is too small for the commit dialog'
  endif
endfunc

" A repository where a.txt is changed, sub/b.txt is deleted and new.txt is new.
func s:MakeChanges()
  let dir = s:MakeRepo()
  call system('git config user.name test && git config user.email test@example.com')
  call writefile(['one', 'TWO', 'three'], 'a.txt')
  call delete('sub/b.txt')
  call writefile(['new'], 'new.txt')
  return dir
endfunc

" The Commit Dialog: what it shows, the order of the Tab key, the label of the
" button, and where it is.
func Test_avim_commit_dialog()
  call s:SkipSmallScreen()
  call s:MakeChanges()
  call avim#Setup()
  " keys sent with "x" in Terminal-Job mode end with an <Esc>
  call win_gotoid(s:Panels().diff)
  let panels = s:Panels()
  let branch = trim(system('git branch --show-current'))
  call assert_false(avim#commit#IsOpen())

  call avim#commit#Open()
  call assert_true(avim#commit#IsOpen())
  let lines = s:Dlg()
  call assert_equal('Committing to branch ' .. branch .. '.', lines[0])
  call assert_equal('Files  (3 of 3 selected)', lines[2])
  " all files are selected, with a check box on the far left
  call assert_match('^\[x\] M a.txt \++2 -1$', lines[3])
  call assert_match('^\[x\] ? new.txt$', lines[4])
  call assert_match('^\[x\] D sub/b.txt \++0 -1$', lines[5])
  call assert_equal('Commit message', lines[7])
  call assert_equal('[ ] Commit and push',
        \ copy(lines)->filter({_, l -> l =~ 'Commit and push'})[0])
  call assert_equal('Commit', trim(lines[-1]))

  " in the middle of the screen, with the shadow one line and two columns
  " off, below it
  let pos = popup_getpos(avim#commit#Popup())
  call assert_equal((&columns - pos.width) / 2 + 1, pos.col)
  call assert_equal((&lines - pos.height) / 2 + 1, pos.line)
  let shadow = popup_getpos(avim#commit#Shadow())
  call assert_equal([pos.line + 1, pos.col + 2, pos.width, pos.height],
        \ [shadow.line, shadow.col, shadow.width, shadow.height])
  call assert_true(popup_getoptions(avim#commit#Shadow()).zindex
        \ < popup_getoptions(avim#commit#Popup()).zindex)

  " the focus is in the files, the line of the cursor is lit
  call assert_match('AvimDlgSel', join(s:DlgTypes(4), ' '))
  call assert_match('AvimDlgLabelFocus', join(s:DlgTypes(3), ' '))

  " the keys go to the dialog, not to the window behind it
  let curwin = win_getid()
  call feedkeys('jjk', 'xt')
  call assert_equal(curwin, win_getid())
  call assert_match('AvimDlgSel', join(s:DlgTypes(5), ' '))
  call assert_notmatch('AvimDlgSel\>', join(s:DlgTypes(4), ' '))

  " Space unselects, Enter selects, "a" unselects all and selects all
  call feedkeys(' ', 'xt')
  call assert_match('^\[ \] ? new.txt$', s:Dlg()[4])
  call assert_equal('Files  (2 of 3 selected)', s:Dlg()[2])
  call feedkeys("\<CR>", 'xt')
  call assert_match('^\[x\] ? new.txt$', s:Dlg()[4])
  call feedkeys('a', 'xt')
  call assert_equal('Files  (0 of 3 selected)', s:Dlg()[2])
  call feedkeys('a', 'xt')
  call assert_equal('Files  (3 of 3 selected)', s:Dlg()[2])

  " Tab: the message, the push check box, the button, and around again
  call feedkeys("\<Tab>", 'xt')
  call assert_match('AvimDlgLabelFocus', join(s:DlgTypes(8), ' '))
  " the line of the cursor in the files is dim now
  call assert_notmatch('AvimDlgSel\>', join(s:DlgTypes(5), ' '))
  call assert_match('AvimDlgSelNC', join(s:DlgTypes(5), ' '))
  call feedkeys("\<Tab>", 'xt')
  let crow = index(s:Dlg(), '[ ] Commit and push') + 1
  call assert_true(crow > 1)
  call assert_match('AvimDlgSel', join(s:DlgTypes(crow), ' '))
  call assert_equal('Commit', trim(s:Dlg()[-1]))
  " selecting the check box renames the button, and back again
  call feedkeys(' ', 'xt')
  call assert_equal('[x] Commit and push',
        \ s:Dlg()->filter({_, l -> l =~ 'Commit and push'})[0])
  call assert_equal('Commit and push', trim(s:Dlg()[-1]))
  call feedkeys('x', 'xt')
  call assert_equal('[ ] Commit and push',
        \ s:Dlg()->filter({_, l -> l =~ 'Commit and push'})[0])
  call assert_equal('Commit', trim(s:Dlg()[-1]))
  call feedkeys("\<Tab>", 'xt')
  call assert_match('AvimDlgBtnFocus', join(s:DlgTypes(len(s:Dlg())), ' '))
  call feedkeys("\<Tab>", 'xt')
  call assert_match('AvimDlgSel\>', join(s:DlgTypes(5), ' '))
  " and back
  call feedkeys("\<S-Tab>", 'xt')
  call assert_match('AvimDlgBtnFocus', join(s:DlgTypes(len(s:Dlg())), ' '))
  call assert_equal('Commit', trim(s:Dlg()[-1]))

  " Escape closes it
  call feedkeys("\<Esc>", 'xt')
  call assert_false(avim#commit#IsOpen())
  call assert_equal([], popup_list())
endfunc

" The terminal cursor is hidden while the dialog is open, so it does not draw
" a cell on top of the popup.  The message keeps its own caret.
func Test_avim_commit_dialog_hides_cursor()
  call s:SkipSmallScreen()
  call s:MakeChanges()
  call avim#Setup()
  " keys sent with "x" in Terminal-Job mode end with an <Esc>
  call win_gotoid(s:Panels().diff)
  let save_ve = &t_ve
  try
    let &t_ve = 'AVIM-CURSOR'
    call avim#commit#Open()
    call assert_true(avim#commit#IsOpen())
    call assert_equal('', &t_ve)
    call feedkeys("\<Tab>", 'xt')
    call assert_match('AvimDlgCursor', join(s:DlgTypes(9), ' '))
    call feedkeys("\<Esc>", 'xt')
    call assert_false(avim#commit#IsOpen())
    " The dialog puts the sequence back, then Standard Mode hides the cursor
    " again.
    call assert_equal('', &t_ve)
  finally
    call avim#commit#Close()
    let &t_ve = save_ve
  endtry
endfunc

" The text area: typing, new lines, deleting and the cursor.
func Test_avim_commit_dialog_message()
  call s:SkipSmallScreen()
  call s:MakeChanges()
  call avim#Setup()
  " keys sent with "x" in Terminal-Job mode end with an <Esc>
  call win_gotoid(s:Panels().diff)
  call avim#commit#Open()
  call feedkeys("\<Tab>", 'xt')
  let first = 8 + 1
  call feedkeys('Fix ém', 'xt')
  call assert_equal('Fix ém', s:Dlg()[first - 1])
  call feedkeys("\<BS>m", 'xt')
  call assert_equal('Fix ém', s:Dlg()[first - 1])
  call feedkeys("\<CR>\<CR>Details", 'xt')
  call assert_equal(['Fix ém', '', 'Details'], s:Dlg()[first - 1 : first + 1])
  call assert_match('AvimDlgCursor', join(s:DlgTypes(first + 2), ' '))
  call feedkeys("\<Left>\<Left>\<BS>", 'xt')
  call assert_equal('Detals', s:Dlg()[first + 1])
  call feedkeys("\<Home>\<BS>", 'xt')
  call assert_equal(['Fix ém', 'Detals'], [s:Dlg()[first - 1], s:Dlg()[first]])
  call feedkeys("\<Up>\<End>!\<Down>\<Home>\<Del>", 'xt')
  call assert_equal('Fix ém!', s:Dlg()[first - 1])
  call assert_equal('etals', s:Dlg()[first])
  " delete a word
  call feedkeys("\<Up>\<End>\<C-W>", 'xt')
  call assert_equal('Fix', s:Dlg()[first - 1])
  call feedkeys("\<Esc>", 'xt')
endfunc

" A message with more lines than there is room for scrolls.
func Test_avim_commit_dialog_message_scroll()
  call s:SkipSmallScreen()
  call s:MakeChanges()
  call avim#Setup()
  " keys sent with "x" in Terminal-Job mode end with an <Esc>
  call win_gotoid(s:Panels().diff)
  call avim#commit#Open()
  let first = 8 + 1
  call feedkeys("\<Tab>1\<CR>2\<CR>3\<CR>4\<CR>5\<CR>6\<CR>7", 'xt')
  call assert_equal(['3', '4', '5', '6', '7'], s:Dlg()[first - 1 : first + 3])
  call assert_match('AvimDlgCursor', join(s:DlgTypes(first + 4), ' '))
  call feedkeys("\<Up>\<Up>\<Up>\<Up>\<Up>", 'xt')
  call assert_equal(['2', '3', '4', '5', '6'], s:Dlg()[first - 1 : first + 3])
  " a long line scrolls sideways, the cursor stays in view
  call feedkeys("\<Esc>", 'xt')
  call avim#commit#Reset()
  call avim#commit#Open()
  call feedkeys("\<Tab>" .. repeat('abcdefghij', 12), 'xt')
  let line = s:Dlg()[first - 1]
  call assert_true(strdisplaywidth(line) <= popup_getpos(avim#commit#Popup()).core_width)
  call assert_equal('j', line[-1 :])
  call assert_match('AvimDlgCursor', join(s:DlgTypes(first), ' '))
  call feedkeys("\<Esc>", 'xt')
endfunc

" The commit: what is selected is committed, the rest is not, also when it
" was staged already.
func Test_avim_commit_dialog_commit()
  call s:SkipSmallScreen()
  call s:MakeChanges()
  call avim#Setup()
  " keys sent with "x" in Terminal-Job mode end with an <Esc>
  call win_gotoid(s:Panels().diff)
  " staged before, then not selected: it must stay as it is
  call system('git add new.txt')
  call avim#commit#Open()
  " empty message
  call feedkeys("\<Tab>\<Tab>\<Tab>\<CR>", 'xt')
  call assert_true(avim#commit#IsOpen())
  call assert_equal('Write a commit message.', trim(s:Dlg()[-2]))
  call assert_match('AvimDlgErr', join(s:DlgTypes(len(s:Dlg()) - 1), ' '))
  call assert_match('AvimDlgLabelFocus', join(s:DlgTypes(8), ' '))
  " nothing selected: back to the files, "a", and to the button
  call feedkeys("\<S-Tab>a\<Tab>\<Tab>\<Tab>\<CR>", 'xt')
  call assert_true(avim#commit#IsOpen())
  call assert_equal('Select at least one file.', trim(s:Dlg()[-2]))
  call assert_equal('Files  (0 of 3 selected)', s:Dlg()[2])
  " the files, then the message
  call feedkeys("a", 'xt')
  call feedkeys("j ", 'xt')
  call assert_equal('Files  (2 of 3 selected)', s:Dlg()[2])
  call feedkeys("\<Tab>Change a\<CR>\<CR>The body.\<Tab>\<Tab>\<CR>", 'xt')
  call WaitForAssert({-> assert_false(avim#commit#IsOpen())})
  call assert_equal(['Change a', '', 'The body.'],
        \ systemlist('git log -1 --format=%B')[: 2])
  call assert_equal(['D	sub/b.txt', 'M	a.txt'],
        \ sort(systemlist('git show --name-status --format= HEAD')))
  " not selected, so not committed and not touched: still staged
  call assert_equal(['A  new.txt'], systemlist('git status --short'))
  call assert_equal(2, len(systemlist('git log --oneline')))
  call assert_equal([], popup_list())
endfunc

" What is not selected is not touched: a file that has staged changes keeps
" them, one that has both staged and unstaged changes keeps both.  What is
" selected is committed as it is in the working tree.
func Test_avim_commit_dialog_leaves_the_rest_alone()
  call s:SkipSmallScreen()
  call s:MakeRepo()
  call system('git config user.name test && git config user.email test@example.com')
  call writefile(['1'], 'staged.txt')
  call writefile(['1'], 'partial.txt')
  call writefile(['1'], 'chosen.txt')
  call system('git add -A && git commit -q -m base')
  call writefile(['2'], 'staged.txt')
  call system('git add staged.txt')
  call writefile(['2'], 'partial.txt')
  call system('git add partial.txt')
  call writefile(['3'], 'partial.txt')
  call writefile(['2'], 'chosen.txt')
  call system('git add chosen.txt')
  call writefile(['3'], 'chosen.txt')
  " added to the index and deleted again, and a name that needs quoting
  call writefile(['x'], 'gone.txt')
  call system('git add gone.txt')
  call delete('gone.txt')
  call writefile(['q'], 'we ird"n.txt')
  let before = systemlist('git status --short')
  call avim#Setup()
  " keys sent with "x" in Terminal-Job mode end with an <Esc>
  call win_gotoid(s:Panels().diff)
  call avim#commit#Open()
  " everything is selected: unselect all, then select "chosen.txt" and the
  " odd name only
  call feedkeys('a', 'xt')
  let nfiles = len(filter(copy(s:Dlg()),
        \ {_, l -> l =~ '^\[ \] ' && l !~ 'Commit and push'}))
  call assert_equal(5, nfiles, join(s:Dlg(), "\n"))
  for i in range(nfiles)
    let line = s:Dlg()[3 + i]
    if line =~ ' chosen.txt\>' || line =~ ' we ird"n.txt'
      call feedkeys(' ', 'xt')
    endif
    call feedkeys('j', 'xt')
  endfor
  call assert_equal('Files  (2 of 5 selected)', s:Dlg()[2])
  call feedkeys("\<Tab>Only these\<Tab>\<Tab>\<CR>", 'xt')
  call WaitForAssert({-> assert_false(avim#commit#IsOpen())})
  " (git quotes the odd name in its output)
  call assert_equal(['"we ird\"n.txt"', 'chosen.txt'],
        \ sort(systemlist('git show --name-only --format= HEAD')))
  call assert_equal(['3'], systemlist('git show HEAD:chosen.txt'))
  " the rest is as it was: staged stays staged, partial has both
  let after = systemlist('git status --short')
  call assert_equal('M  staged.txt', copy(after)->filter({_, l -> l =~ 'staged'})[0])
  call assert_equal('MM partial.txt', copy(after)->filter({_, l -> l =~ 'partial'})[0])
  call assert_equal(['2'], systemlist('git show :staged.txt'))
  call assert_equal(['2'], systemlist('git show :partial.txt'))
  call assert_equal(['3'], readfile('partial.txt'))
endfunc

" A deletion that is staged already, like the old name after "git mv", is not
" in the working tree and not in the index: "git add" does not know the path.
func Test_avim_commit_dialog_staged_rename()
  call s:SkipSmallScreen()
  call s:MakeRepo()
  call system('git config user.name test && git config user.email test@example.com')
  call system('git mv sub/b.txt moved.txt')
  call writefile(['changed after the move'], 'moved.txt')
  call writefile(['one', 'TWO', 'three'], 'a.txt')
  call writefile(['new'], 'new.txt')
  call writefile(['new'], 'vanished.txt')
  call avim#Setup()
  " keys sent with "x" in Terminal-Job mode end with an <Esc>
  call win_gotoid(s:Panels().diff)
  call avim#commit#Open()
  call assert_equal('Files  (5 of 5 selected)', s:Dlg()[2])
  " a new file that is gone when the button is pressed is not a problem either
  call delete('vanished.txt')
  call feedkeys("\<Tab>Move b\<Tab>\<Tab>\<CR>", 'xt')
  call WaitForAssert({-> assert_false(avim#commit#IsOpen(), join(s:Dlg(), "\n"))})
  call assert_equal(['Move b'], systemlist('git log -1 --format=%s'))
  call assert_equal(['A	moved.txt', 'A	new.txt', 'D	sub/b.txt', 'M	a.txt'],
        \ sort(systemlist('git show --name-status --no-renames --format= HEAD')))
  call assert_equal(['changed after the move'], systemlist('git show HEAD:moved.txt'))
  call assert_equal('', system('git status --short'))
endfunc

" Only a staged deletion is selected: there is nothing to add, and the files
" that are not selected must not be staged.
func Test_avim_commit_dialog_staged_deletion_only()
  call s:SkipSmallScreen()
  call s:MakeRepo()
  call system('git config user.name test && git config user.email test@example.com')
  call system('git rm -q a.txt')
  call writefile(['new'], 'new.txt')
  call avim#Setup()
  " keys sent with "x" in Terminal-Job mode end with an <Esc>
  call win_gotoid(s:Panels().diff)
  call avim#commit#Open()
  call feedkeys('j ', 'xt')
  call assert_equal('Files  (1 of 2 selected)', s:Dlg()[2])
  call feedkeys("\<Tab>Remove a\<Tab>\<Tab>\<CR>", 'xt')
  call WaitForAssert({-> assert_false(avim#commit#IsOpen(), join(s:Dlg(), "\n"))})
  call assert_equal(['D	a.txt'],
        \ systemlist('git show --name-status --format= HEAD'))
  call assert_equal(['?? new.txt'], systemlist('git status --short'))
endfunc

" When "git add" fails the dialog says why, and nothing is committed.
func Test_avim_commit_dialog_add_fails()
  call s:SkipSmallScreen()
  call s:MakeChanges()
  call avim#Setup()
  " keys sent with "x" in Terminal-Job mode end with an <Esc>
  call win_gotoid(s:Panels().diff)
  call avim#commit#Open()
  call writefile([], '.git/index.lock')
  call feedkeys("\<Tab>Locked\<Tab>\<Tab>\<CR>", 'xt')
  call WaitForAssert({-> assert_match('^git add failed: \S', trim(s:Dlg()[-2]))})
  call assert_true(avim#commit#IsOpen())
  call assert_equal(1, len(systemlist('git log --oneline')))
  call delete('.git/index.lock')
  call feedkeys("\<CR>", 'xt')
  call WaitForAssert({-> assert_false(avim#commit#IsOpen())})
  call assert_equal(['Locked'], systemlist('git log -1 --format=%s'))
endfunc

" Put a hook in the repository.
func s:MakeHook(name, body)
  let hook = '.git/hooks/' .. a:name
  call writefile(['#!/bin/sh'] + a:body, hook)
  call setfperm(hook, 'rwxr-xr-x')
endfunc

" Open the dialog with "a.txt" selected only, and press the button.
func s:CommitWithMessage(text)
  call avim#commit#Open()
  call feedkeys("a", 'xt')
  call feedkeys("j ", 'xt')
  call feedkeys("\<Tab>" .. a:text .. "\<Tab>\<Tab>\<CR>", 'xt')
endfunc

" A slow hook does not block the editor: a timer runs, the dialog shows that
" it is busy, and the commit is made when the hook is done.
func Test_avim_commit_dialog_slow_hook()
  CheckUnix
  call s:SkipSmallScreen()
  call s:MakeChanges()
  call s:MakeHook('pre-commit', ['sleep 2'])
  call avim#Setup()
  " keys sent with "x" in Terminal-Job mode end with an <Esc>
  call win_gotoid(s:Panels().diff)
  let g:ticks = 0
  let timer = timer_start(50, {-> execute('let g:ticks += 1')}, {'repeat': -1})
  call s:CommitWithMessage('Slow')
  call assert_true(avim#commit#IsOpen())
  call WaitForAssert({-> assert_match('Committing \.\.\. \d\+s', trim(s:Dlg()[-2]))})
  " the spinner moves
  let first = s:Dlg()[-2]
  call WaitForAssert({-> assert_notequal(first, s:Dlg()[-2])})
  " other keys are ignored while it runs
  call feedkeys('abc', 'xt')
  call assert_match('Committing', trim(s:Dlg()[-2]))
  call WaitForAssert({-> assert_false(avim#commit#IsOpen())}, 8000)
  call assert_true(g:ticks > 20, 'ticks: ' .. g:ticks)
  call assert_equal(['Slow'], systemlist('git log -1 --format=%s'))
  call timer_stop(timer)
  unlet g:ticks
endfunc

" A hook that asks a question gets a terminal: its output is shown in the
" dialog, and the keys that are typed go to it.
func Test_avim_commit_dialog_hook_asks()
  CheckUnix
  call s:SkipSmallScreen()
  call s:MakeChanges()
  call s:MakeHook('pre-commit', [
        \ '# git gives a hook no standard input, a hook that asks uses the terminal',
        \ 'exec < /dev/tty || { echo "NO TERMINAL"; exit 1; }',
        \ 'printf "Really? [y/N] "',
        \ 'read answer',
        \ 'echo "answer: $answer"',
        \ 'test "$answer" = yes'])
  call avim#Setup()
  " keys sent with "x" in Terminal-Job mode end with an <Esc>
  call win_gotoid(s:Panels().diff)
  call s:CommitWithMessage('Asked')
  call WaitForAssert({-> assert_match('^Really? \[y/N\]', s:Dlg()[2])})
  call assert_match('Keys go to git', s:Dlg()[-1])
  call feedkeys("yes\<CR>", 'xt')
  call WaitForAssert({-> assert_false(avim#commit#IsOpen())})
  call assert_equal(['Asked'], systemlist('git log -1 --format=%s'))
endfunc

" The lines of the error dialog, without the spaces at the end.  Empty until
" the dialog exists, so a wait can poll this.
func s:ErrorText()
  let id = avim#commit#ErrorPopup()
  if id == 0
    return []
  endif
  return map(getbufline(winbufnr(id), 1, '$'), {_, l -> trim(l, " \t", 2)})
endfunc

func s:ErrorTitle()
  let id = avim#commit#ErrorPopup()
  if id == 0
    return ''
  endif
  return get(popup_getoptions(id), 'title', '')
endfunc

" A bare repository, added as a remote.  It is not inside the work tree, so
" it does not show up as a file in the dialog.
func s:BareRemote(name)
  let bare = tempname() .. '-bare.git'
  call system(['git', 'init', '-q', '--bare', bare])
  call assert_equal(0, v:shell_error, bare)
  call system(['git', 'remote', 'add', a:name, bare])
  call assert_equal(0, v:shell_error, a:name)
  return bare
endfunc

" Subjects on "branch" in a bare repository.  Empty when the branch is not
" there: a bare repo's HEAD is not the branch that was pushed when the names
" differ.
func s:RemoteSubjects(bare, branch)
  let got = systemlist(['git', '--git-dir', a:bare, 'log',
        \ 'refs/heads/' .. a:branch, '--format=%s'])
  return v:shell_error == 0 ? got : []
endfunc

func s:Branch()
  return trim(system(['git', 'branch', '--show-current']))
endfunc

" Press the button with the push check box on and every file selected.
func s:PushAll(text)
  call avim#commit#Open()
  call feedkeys("\<Tab>" .. a:text .. "\<Tab> \<Tab>\<CR>", 'xt')
endfunc

" A hook that fails opens an error dialog over the Commit Dialog.  Esc closes
" only that dialog.  The message is still there, and nothing was committed.
func Test_avim_commit_dialog_hook_fails()
  CheckUnix
  call s:SkipSmallScreen()
  call s:MakeChanges()
  call s:MakeHook('pre-commit', ['echo "line one"', 'echo "BAD STYLE in a.txt"', 'exit 1'])
  call avim#Setup()
  " keys sent with "x" in Terminal-Job mode end with an <Esc>
  call win_gotoid(s:Panels().diff)
  call s:CommitWithMessage('Nope')
  call WaitForAssert({-> assert_match('The commit failed', s:ErrorTitle())})
  call assert_equal('exit status 1.', s:ErrorText()[0])
  call assert_true(index(s:ErrorText(), 'line one') >= 0, join(s:ErrorText(), "\n"))
  call assert_true(index(s:ErrorText(), 'BAD STYLE in a.txt') >= 0,
        \ join(s:ErrorText(), "\n"))
  " x does not close it, and the text does not go into the message
  call feedkeys('xabc', 'xt')
  call assert_match('The commit failed', s:ErrorTitle())
  call assert_true(avim#commit#IsOpen())
  call feedkeys("\<Esc>", 'xt')
  call assert_equal(0, avim#commit#ErrorPopup())
  call assert_true(avim#commit#IsOpen())
  call assert_equal('Files  (1 of 3 selected)', s:Dlg()[2])
  call assert_equal('BAD STYLE in a.txt', trim(s:Dlg()[-2]))
  call assert_match('AvimDlgErr', join(s:DlgTypes(len(s:Dlg()) - 1), ' '))
  call assert_equal('Nope', s:Dlg()[8])
  call assert_equal(1, len(systemlist('git log --oneline')))
  call feedkeys("\<Esc>", 'xt')
  call assert_false(avim#commit#IsOpen())
endfunc

" The check box starts off, so a commit does not push and does not set an
" upstream.
func Test_avim_commit_dialog_does_not_push()
  call s:SkipSmallScreen()
  call s:MakeChanges()
  let bare = s:BareRemote('origin')
  let branch = s:Branch()
  call avim#Setup()
  " keys sent with "x" in Terminal-Job mode end with an <Esc>
  call win_gotoid(s:Panels().diff)
  call avim#commit#Open()
  call feedkeys("\<Tab>Local only\<Tab>\<Tab>\<CR>", 'xt')
  call WaitForAssert({-> assert_false(avim#commit#IsOpen())})
  call assert_equal(['Local only'], systemlist(['git', 'log', '-1', '--format=%s']))
  call assert_equal([], s:RemoteSubjects(bare, branch))
  call system(['git', 'rev-parse', '--abbrev-ref', '@{upstream}'])
  call assert_notequal(0, v:shell_error)
endfunc

" No upstream and a remote named origin: the whole branch is pushed there,
" including a commit that was made before the dialog was opened.  A second
" remote is left alone.  The next push uses the upstream that was just set.
func Test_avim_commit_dialog_push_origin()
  call s:SkipSmallScreen()
  call s:MakeChanges()
  let origin = s:BareRemote('origin')
  let other = s:BareRemote('other')
  call system(['git', 'add', 'a.txt'])
  call system(['git', 'commit', '-q', '-m', 'earlier'])
  call assert_equal(0, v:shell_error)
  let branch = s:Branch()
  call avim#Setup()
  " keys sent with "x" in Terminal-Job mode end with an <Esc>
  call win_gotoid(s:Panels().diff)
  call s:PushAll('Later')
  call WaitForAssert({-> assert_false(avim#commit#IsOpen())}, 10000)
  call assert_equal(['Later', 'earlier', 'init'], s:RemoteSubjects(origin, branch))
  call assert_equal([], s:RemoteSubjects(other, branch))
  call assert_equal('origin/' .. branch,
        \ trim(system(['git', 'rev-parse', '--abbrev-ref', '@{upstream}'])))
  call writefile(['more'], 'more.txt')
  call s:PushAll('Second')
  call WaitForAssert({-> assert_false(avim#commit#IsOpen())}, 10000)
  call assert_equal('Second', s:RemoteSubjects(origin, branch)[0])
  call assert_equal([], s:RemoteSubjects(other, branch))
  call assert_equal('origin/' .. branch,
        \ trim(system(['git', 'rev-parse', '--abbrev-ref', '@{upstream}'])))
endfunc

" An upstream that is not origin is the one that is pushed to, even when
" origin also exists.
func Test_avim_commit_dialog_push_upstream()
  call s:SkipSmallScreen()
  call s:MakeChanges()
  let github = s:BareRemote('github')
  let origin = s:BareRemote('origin')
  let branch = s:Branch()
  call system(['git', 'push', '-q', '-u', 'github', 'HEAD'])
  call assert_equal(0, v:shell_error)
  call avim#Setup()
  " keys sent with "x" in Terminal-Job mode end with an <Esc>
  call win_gotoid(s:Panels().diff)
  call s:PushAll('Tracked')
  call WaitForAssert({-> assert_false(avim#commit#IsOpen())}, 10000)
  call assert_equal(['Tracked', 'init'], s:RemoteSubjects(github, branch))
  call assert_equal([], s:RemoteSubjects(origin, branch))
  call assert_equal('github/' .. branch,
        \ trim(system(['git', 'rev-parse', '--abbrev-ref', '@{upstream}'])))
endfunc

" The only remote is not named origin, and the branch name has a slash.
func Test_avim_commit_dialog_push_one_remote()
  call s:SkipSmallScreen()
  call s:MakeChanges()
  call system(['git', 'checkout', '-q', '-b', 'feature/push'])
  call assert_equal(0, v:shell_error)
  let github = s:BareRemote('github')
  call avim#Setup()
  " keys sent with "x" in Terminal-Job mode end with an <Esc>
  call win_gotoid(s:Panels().diff)
  call s:PushAll('Feature')
  call WaitForAssert({-> assert_false(avim#commit#IsOpen())}, 10000)
  call assert_equal(['Feature', 'init'], s:RemoteSubjects(github, 'feature/push'))
  call assert_equal('github/feature/push',
        \ trim(system(['git', 'rev-parse', '--abbrev-ref', '@{upstream}'])))
endfunc

" The push is refused before git add: nothing is staged and nothing is
" committed.  Detached, no remote, and several remotes with no origin.
func Test_avim_commit_dialog_push_refused()
  call s:SkipSmallScreen()
  call s:MakeChanges()
  call avim#Setup()
  " keys sent with "x" in Terminal-Job mode end with an <Esc>
  call win_gotoid(s:Panels().diff)
  let log = systemlist(['git', 'log', '--oneline'])
  let short = systemlist(['git', 'status', '--short'])
  call s:PushAll('Nope')
  call assert_true(avim#commit#IsOpen())
  call assert_equal('There is no remote.', trim(s:Dlg()[-2]))
  call assert_equal('Commit and push', trim(s:Dlg()[-1]))
  " no output is an empty string, not an empty list
  call assert_equal(0, len(systemlist(['git', 'diff', '--cached', '--name-only'])))
  call assert_equal(log, systemlist(['git', 'log', '--oneline']))
  call assert_equal(short, systemlist(['git', 'status', '--short']))
  call feedkeys("\<Esc>", 'xt')

  call s:BareRemote('github')
  call s:BareRemote('gitlab')
  call s:PushAll('Nope')
  call assert_true(avim#commit#IsOpen())
  call assert_match('no origin remote', trim(s:Dlg()[-2]))
  call assert_equal(log, systemlist(['git', 'log', '--oneline']))
  call assert_equal(0, len(systemlist(['git', 'diff', '--cached', '--name-only'])))
  call feedkeys("\<Esc>", 'xt')

  call system(['git', 'checkout', '-q', '--detach'])
  call assert_equal(0, v:shell_error)
  call s:PushAll('Nope')
  call assert_true(avim#commit#IsOpen())
  call assert_equal('A detached HEAD is not pushed from here.', trim(s:Dlg()[-2]))
  call assert_equal(log, systemlist(['git', 'log', '--oneline']))
  call feedkeys("\<Esc>", 'xt')
  call assert_false(avim#commit#IsOpen())
endfunc

" A slow pre-push hook does not block the editor, and the spinner says that
" the push is what is running.
func Test_avim_commit_dialog_push_slow()
  CheckUnix
  call s:SkipSmallScreen()
  call s:MakeChanges()
  let bare = s:BareRemote('origin')
  let branch = s:Branch()
  call s:MakeHook('pre-push', ['sleep 2'])
  call avim#Setup()
  " keys sent with "x" in Terminal-Job mode end with an <Esc>
  call win_gotoid(s:Panels().diff)
  let g:ticks = 0
  let timer = timer_start(50, {-> execute('let g:ticks += 1')}, {'repeat': -1})
  call s:PushAll('Slow push')
  call WaitForAssert({-> assert_match('Pushing \.\.\. \d\+s',
        \ s:Dlg()[0] .. "\n" .. get(s:Dlg(), -2, ''))}, 8000)
  call WaitForAssert({-> assert_false(avim#commit#IsOpen())}, 8000)
  call assert_true(g:ticks > 20, 'ticks: ' .. g:ticks)
  call assert_equal(['Slow push', 'init'], s:RemoteSubjects(bare, branch))
  call timer_stop(timer)
  unlet g:ticks
endfunc

" A pre-push hook that asks reads the ref list first, then the terminal.
func Test_avim_commit_dialog_push_asks()
  CheckUnix
  call s:SkipSmallScreen()
  call s:MakeChanges()
  let bare = s:BareRemote('origin')
  let branch = s:Branch()
  call s:MakeHook('pre-push', [
        \ '# stdin is the ref list, a question uses the terminal',
        \ 'while read local_ref local_sha remote_ref remote_sha; do',
        \ '  :',
        \ 'done',
        \ 'exec < /dev/tty || { echo "NO TERMINAL"; exit 1; }',
        \ 'printf "Really? [y/N] "',
        \ 'read answer',
        \ 'test "$answer" = yes'])
  call avim#Setup()
  " keys sent with "x" in Terminal-Job mode end with an <Esc>
  call win_gotoid(s:Panels().diff)
  call s:PushAll('Asked push')
  call WaitForAssert({-> assert_match('Really?', join(s:Dlg(), "\n"))}, 8000)
  call assert_match('Keys go to git', s:Dlg()[-1])
  call feedkeys("yes\<CR>", 'xt')
  call WaitForAssert({-> assert_false(avim#commit#IsOpen())}, 8000)
  call assert_equal(['Asked push', 'init'], s:RemoteSubjects(bare, branch))
endfunc

" A failed push keeps the commit, shows the output, and closes both dialogs.
func Test_avim_commit_dialog_push_fails()
  CheckUnix
  call s:SkipSmallScreen()
  call s:MakeChanges()
  let bare = s:BareRemote('origin')
  let branch = s:Branch()
  call s:MakeHook('pre-push', ['echo "line one"', 'echo "REJECTED by hook"', 'exit 1'])
  call avim#Setup()
  " keys sent with "x" in Terminal-Job mode end with an <Esc>
  call win_gotoid(s:Panels().diff)
  call s:PushAll('Kept')
  call WaitForAssert({-> assert_match('The push failed', s:ErrorTitle())}, 8000)
  call assert_equal('The commit was kept.', s:ErrorText()[0])
  call assert_match('^exit status ', s:ErrorText()[1])
  call assert_match('line one', join(s:ErrorText(), "\n"))
  call assert_match('REJECTED by hook', join(s:ErrorText(), "\n"))
  call assert_true(avim#commit#IsOpen())
  call assert_equal(['Kept'], systemlist(['git', 'log', '-1', '--format=%s']))
  call assert_equal([], s:RemoteSubjects(bare, branch))
  call feedkeys('abc', 'xt')
  call feedkeys("\<C-C>", 'xt')
  call assert_false(avim#commit#IsOpen())
  call assert_equal([], popup_list())
  call assert_match('committed .* the push failed', execute('messages'))
  call assert_equal(['Kept'], systemlist(['git', 'log', '-1', '--format=%s']))
endfunc

" Esc during the push keeps the commit and does not leave the lock file.
func Test_avim_commit_dialog_push_cancel()
  CheckUnix
  call s:SkipSmallScreen()
  call s:MakeChanges()
  let bare = s:BareRemote('origin')
  let branch = s:Branch()
  call s:MakeHook('pre-push', ['sleep 30'])
  call avim#Setup()
  " keys sent with "x" in Terminal-Job mode end with an <Esc>
  call win_gotoid(s:Panels().diff)
  call s:PushAll('Cancel push')
  call WaitForAssert({-> assert_match('Pushing \.\.\. \d\+s',
        \ s:Dlg()[0] .. "\n" .. get(s:Dlg(), -2, ''))}, 8000)
  call feedkeys("\<Esc>", 'xt')
  call WaitForAssert({-> assert_false(avim#commit#IsOpen())}, 8000)
  call assert_match('the push was cancelled', execute('messages'))
  call assert_equal(['Cancel push'], systemlist(['git', 'log', '-1', '--format=%s']))
  call assert_equal([], s:RemoteSubjects(bare, branch))
  call assert_false(filereadable('.git/index.lock'))
  call assert_equal([], popup_list())
endfunc

" The error pane scrolls with keys, the wheel and the scrollbar.  Esc returns
" to the form and nothing was committed.
func Test_avim_commit_dialog_error_scroll()
  CheckUnix
  call s:SkipSmallScreen()
  call s:MakeChanges()
  let body = map(range(1, 40), {_, n -> 'echo "ROW ' .. n .. '"'})
  call s:MakeHook('pre-commit', body + ['exit 1'])
  call avim#Setup()
  " keys sent with "x" in Terminal-Job mode end with an <Esc>
  call win_gotoid(s:Panels().diff)
  call s:CommitWithMessage('Scroll')
  call WaitForAssert({-> assert_match('The commit failed', s:ErrorTitle())}, 8000)
  let id = avim#commit#ErrorPopup()
  call assert_equal(1, get(popup_getpos(id), 'firstline', 1))
  call assert_equal(320, popup_getoptions(id).zindex)
  call assert_true(popup_getoptions(avim#commit#ErrorShadow()).zindex
        \ < popup_getoptions(id).zindex)
  let pos = popup_getpos(id)
  let shadow = popup_getpos(avim#commit#ErrorShadow())
  call assert_equal([pos.line + 1, pos.col + 2, pos.width, pos.height],
        \ [shadow.line, shadow.col, shadow.width, shadow.height])
  call feedkeys('j', 'xt')
  call assert_equal(2, popup_getpos(id).firstline)
  call feedkeys('k', 'xt')
  call assert_equal(1, popup_getpos(id).firstline)
  " three lines: the default wheel step.  This build has no 'mousescroll'.
  " A mix of modifiers is still that wheel.  The bytes are the modifier
  " prefix and then the same key.
  call feedkeys("\<MouseUp>", 'xt')
  call assert_equal(4, popup_getpos(id).firstline)
  call feedkeys("\<C-S-MouseUp>", 'xt')
  call assert_equal(7, popup_getpos(id).firstline)
  call feedkeys('G', 'xt')
  let pos = popup_getpos(id)
  call assert_equal(max([1, len(s:ErrorText()) - pos.core_height + 1]), pos.firstline)
  call feedkeys('g', 'xt')
  call assert_equal(1, popup_getpos(id).firstline)
  let pos = popup_getpos(id)
  call assert_true(pos.scrollbar)
  " the column just inside the right border, in the lower half
  call test_setmouse(pos.line + pos.height / 2, pos.col + pos.width - 2)
  call feedkeys("\<LeftMouse>", 'xt')
  call assert_equal(2, popup_getpos(id).firstline)
  call feedkeys('abc', 'xt')
  call feedkeys("\<Esc>", 'xt')
  call assert_equal(0, avim#commit#ErrorPopup())
  call assert_true(avim#commit#IsOpen())
  call assert_equal('Scroll', s:Dlg()[8])
  call assert_equal(1, len(systemlist(['git', 'log', '--oneline'])))
  call feedkeys("\<Esc>", 'xt')
  call assert_false(avim#commit#IsOpen())
endfunc

" Esc while a hook runs stops it, like CTRL-C in a terminal, that reaches git
" and the hook: nothing is committed, and git does not leave its lock file.
func Test_avim_commit_dialog_cancel()
  CheckUnix
  call s:SkipSmallScreen()
  call s:MakeChanges()
  call s:MakeHook('pre-commit', ['sleep 30'])
  call avim#Setup()
  " keys sent with "x" in Terminal-Job mode end with an <Esc>
  call win_gotoid(s:Panels().diff)
  call s:CommitWithMessage('Cancel me')
  call WaitForAssert({-> assert_match('Committing', trim(s:Dlg()[-2]))})
  call feedkeys("\<Esc>", 'xt')
  call WaitForAssert({-> assert_equal('Cancelled, nothing was committed.', trim(s:Dlg()[-2]))}, 8000)
  call assert_true(avim#commit#IsOpen())
  call assert_equal(1, len(systemlist('git log --oneline')))
  call assert_false(filereadable('.git/index.lock'))
  " the dialog works again, Escape closes it
  call feedkeys("\<Esc>", 'xt')
  call assert_false(avim#commit#IsOpen())
  call assert_equal([], popup_list())
endfunc

" A merge or a cherry-pick is committed as a whole: git does not take some
" files only.
func Test_avim_commit_dialog_merge()
  CheckUnix
  call s:SkipSmallScreen()
  call s:MakeRepo()
  call system('git config user.name test && git config user.email test@example.com')
  call system('git checkout -q -b side && echo side > side.txt && git add side.txt && git commit -q -m side && git checkout -q -')
  call writefile(['mine'], 'mine.txt')
  call system('git add mine.txt && git commit -q -m mine && git merge -q --no-ff --no-commit side')
  call assert_true(filereadable('.git/MERGE_HEAD'))
  call writefile(['more'], 'more.txt')
  call avim#Setup()
  " keys sent with "x" in Terminal-Job mode end with an <Esc>
  call win_gotoid(s:Panels().diff)
  call avim#commit#Open()
  call assert_match('^Files  (\d of \d selected)', s:Dlg()[2])
  " only some of the files: not possible
  call feedkeys(' ', 'xt')
  call feedkeys("\<Tab>Merged\<Tab>\<Tab>\<CR>", 'xt')
  call assert_true(avim#commit#IsOpen())
  call assert_match('A merge or cherry-pick is not done', trim(s:Dlg()[-2]))
  call assert_equal(['mine'], systemlist('git log -1 --format=%s'))
  " all of them
  call feedkeys(" \<Tab>\<Tab>\<Tab>\<CR>", 'xt')
  call WaitForAssert({-> assert_false(avim#commit#IsOpen())})
  call assert_equal(['Merged'], systemlist('git log -1 --format=%s'))
  call assert_equal(2, len(systemlist('git log -1 --format=%p')[0]->split()))
  call assert_false(filereadable('.git/MERGE_HEAD'))
endfunc

" So many files that the names do not fit on a command line: they go to git in
" a file.
func Test_avim_commit_dialog_many_files()
  CheckUnix
  call s:SkipSmallScreen()
  call s:MakeRepo()
  call system('git config user.name test && git config user.email test@example.com')
  call mkdir('d', 'p')
  let names = map(range(1, 300), {_, n -> 'd/' .. repeat('long', 8) .. printf('-%03d.txt', n)})
  for name in names
    call writefile(['x'], name)
  endfor
  " one that is staged and not selected
  call writefile(['staged'], 'staged.txt')
  call system('git add staged.txt')
  call avim#Setup()
  " keys sent with "x" in Terminal-Job mode end with an <Esc>
  call win_gotoid(s:Panels().diff)
  call avim#commit#Open()
  call assert_equal('Files  (301 of 301 selected)', s:Dlg()[2])
  " the last one is "staged.txt": not selected
  call feedkeys('G ', 'xt')
  call assert_equal('Files  (300 of 301 selected)', s:Dlg()[2])
  call feedkeys("\<Tab>Many\<Tab>\<Tab>\<CR>", 'xt')
  call WaitForAssert({-> assert_false(avim#commit#IsOpen())}, 8000)
  call assert_equal(['Many'], systemlist('git log -1 --format=%s'))
  call assert_equal(300, len(systemlist('git show --name-only --format= HEAD')))
  call assert_equal(['A  staged.txt'], systemlist('git status --short'))
endfunc

" Escape changes nothing: no files are staged or unstaged, and the message
" is there when the dialog is opened again.
func Test_avim_commit_dialog_escape()
  call s:SkipSmallScreen()
  call s:MakeChanges()
  call avim#Setup()
  " keys sent with "x" in Terminal-Job mode end with an <Esc>
  call win_gotoid(s:Panels().diff)
  call system('git add new.txt')
  let before = systemlist('git status --short')
  call avim#commit#Open()
  call feedkeys("j j ", 'xt')
  call feedkeys("\<Tab>My draft", 'xt')
  call feedkeys("\<Tab>\<Tab>", 'xt')
  call feedkeys("\<Esc>", 'xt')
  call assert_false(avim#commit#IsOpen())
  call assert_equal(before, systemlist('git status --short'))
  call assert_equal(1, len(systemlist('git log --oneline')))
  " the files are all selected again, the text is back
  call avim#commit#Open()
  call assert_equal('Files  (3 of 3 selected)', s:Dlg()[2])
  call assert_equal('My draft', s:Dlg()[8])
  " the same keys in the other order: Escape in the text, and a second one
  call feedkeys("\<Esc>", 'xt')
  " opening twice does not make a second dialog
  call avim#commit#Open()
  let id = avim#commit#Popup()
  call avim#commit#Open()
  call assert_equal(id, avim#commit#Popup())
  call assert_equal(2, len(popup_list()))
  call feedkeys("\<C-C>", 'xt')
  call assert_false(avim#commit#IsOpen())
endfunc

" Without changes there is no dialog, and outside a repository neither.
func Test_avim_commit_dialog_nothing_to_commit()
  call s:MakeRepo()
  call avim#Setup()
  " keys sent with "x" in Terminal-Job mode end with an <Esc>
  call win_gotoid(s:Panels().diff)
  call avim#commit#Open()
  call assert_false(avim#commit#IsOpen())
  call assert_match('nothing to commit', execute('messages'))
  cd /
  call avim#commit#Open()
  call assert_false(avim#commit#IsOpen())
endfunc

" Shift+Escape leaves the job of the Main Panel and the Built-In Terminal, so
" that the keys for the panels work.  Escape is for the agent.
func Test_avim_shift_escape_leaves_job_mode()
  call avim#Setup()
  let panels = s:Panels()
  for name in ['main', 'term']
    let buf = winbufnr(panels[name])
    call win_gotoid(panels[name])
    call feedkeys('i', 'xt')
    call assert_notmatch('normal', term_getstatus(buf))
    " <F23> and <F24> are what the sequences of terminals are for
    call feedkeys("\<F23>", 'xt')
    call assert_match('normal', term_getstatus(buf))
    call feedkeys('i', 'xt')
    call assert_notmatch('normal', term_getstatus(buf))
    call feedkeys("\<F24>", 'xt')
    call assert_match('normal', term_getstatus(buf))
    call assert_equal(panels[name], win_getid())
    " Ctrl+Escape is the same
    call feedkeys('i', 'xt')
    call feedkeys("\<F25>", 'xt')
    call assert_match('normal', term_getstatus(buf))
    call feedkeys('i', 'xt')
    call feedkeys("\<F26>", 'xt')
    call assert_match('normal', term_getstatus(buf))
    " CTRL-] works in every terminal
    call feedkeys('i', 'xt')
    call assert_notmatch('normal', term_getstatus(buf))
    call feedkeys("\<C-]>", 'xt')
    call assert_match('normal', term_getstatus(buf))
    " the keys for the panels work
    call feedkeys(' d', 'xt')
    call assert_equal(panels.diff, win_getid())
  endfor
  call win_gotoid(panels.main)
  call assert_notequal('', maparg('<S-Esc>', 't'))
  call assert_notequal('', maparg('<C-]>', 't'))
  call win_gotoid(panels.diff)
  call assert_equal('', maparg('<C-]>', 't'))
  call assert_equal('', maparg('<F23>', 't'))
  call assert_equal('', maparg('<S-Esc>', 't'))
endfunc

" The Commit Dialog is opened with Ctrl+Shift+C, also from the job in a terminal
" window, and with <Space>c.  A terminal that does not tell the difference
" between Ctrl+C and Ctrl+Shift+C sends Ctrl+C.
func Test_avim_commit_dialog_mappings()
  call avim#Setup()
  let panels = s:Panels()
  call win_gotoid(panels.diff)
  for key in ['<F20>', '<F21>', '<F22>']
    call assert_match('avim#commit#Open()', maparg(key, 'n'), key)
    call assert_match('avim#commit#Open()', maparg(key, 't'), key)
  endfor
  call assert_match('avim#commit#Open()', maparg('<Space>c', 'n'))
  " the sequences of terminals that tell Ctrl+Shift+C from Ctrl+C
  call assert_equal("\<Esc>[99;6u", &t_FA)
  call assert_equal("\<Esc>[27;6;99~", &t_FB)
  call assert_equal("\<Esc>[27;6;67~", &t_FC)
  call assert_equal("\<Esc>[27;2u", &t_FD)
  call assert_equal("\<Esc>[27;2;27~", &t_FE)
  call assert_equal("\<Esc>[27;5u", &t_FF)
  call assert_equal("\<Esc>[27;5;27~", &t_FG)
  call assert_equal('', maparg('<C-C>', 'n'))
  call assert_equal('', maparg('<C-C>', 't'))
  call assert_equal('', maparg('<C-S-C>', 'n'))
  call assert_equal('', maparg('<C-S-C>', 't'))
  " CTRL-C itself does not open the dialog, in Standard Mode
  call feedkeys("\<C-C>", 'xt')
  call assert_false(avim#commit#IsOpen())
endfunc

" The Main Panel shows a choice of agent harness, until one is started.  Never
" start the real programs: a fake "claude" is first in $PATH.
func s:FakeHarness(name)
  let bin = tempname()
  call mkdir(bin, 'p')
  call writefile(['#!/bin/sh', 'echo FAKE-' .. toupper(a:name) .. ' "$@"', 'exec sleep 30'], bin .. '/' .. a:name)
  call setfperm(bin .. '/' .. a:name, 'rwxr-xr-x')
  return bin
endfunc

func s:PickerLines()
  return map(getbufline(winbufnr(s:Panels().main), 1, '$'), {_, l -> trim(l)})
endfunc

func Test_avim_agent_picker()
  unlet g:avim_harness
  call s:MakeRepo()
  call avim#Setup()
  let panels = s:Panels()
  let buf = winbufnr(panels.main)
  " no terminal in the Main Panel, the choice is its first tab
  call assert_equal('nofile', getbufvar(buf, '&buftype'))
  call assert_equal(['Agent'], avim#TabLabels())
  let lines = filter(s:PickerLines(), {_, l -> l != ''})
  call assert_equal('Choose the agent harness', lines[0])
  call assert_match('^▸ 1  Claude \+starts `claude`$', lines[1])
  call assert_match('^2  Copilot \+starts `copilot`$', lines[2])
  call assert_match('^3  Other\.\.\. \+type the command to start$', lines[3])
  " docked at the top-left: right below the top, with a small margin
  let raw = getbufline(buf, 1, '$')
  let title = match(raw, 'Choose')
  call assert_inrange(0, 2, title)
  call assert_match('^ \{1,2}Choose', raw[title])
  " nothing is running in the Main Panel
  call assert_equal('', term_getstatus(buf))
  call assert_equal(0, getbufvar(buf, '&number'))

  " the selected line is lit, it follows j and k
  func! s:Selected(buf)
    for lnum in range(1, line('$', bufwinid(a:buf)))
      if index(map(prop_list(lnum, {'bufnr': a:buf}), {_, p -> p.type}), 'AvimSelected') >= 0
        return trim(getbufline(a:buf, lnum)[0])
      endif
    endfor
    return ''
  endfunc
  call assert_match('^▸ 1  Claude', s:Selected(buf))
  call win_gotoid(panels.main)
  call feedkeys('j', 'xt')
  call assert_match('^▸ 2  Copilot', s:Selected(buf))
  call feedkeys("\<Down>j", 'xt')
  call assert_match('^▸ 1  Claude', s:Selected(buf))
  call feedkeys('k', 'xt')
  call assert_match('^▸ 3  Other', s:Selected(buf))
  call feedkeys("\<Up>", 'xt')
  call assert_match('^▸ 2  Copilot', s:Selected(buf))

  " the keys for the panels still work, the panels are all there
  call feedkeys(' d', 'xt')
  call assert_equal(panels.diff, win_getid())
  call assert_equal(panels, s:Panels())
  delfunc s:Selected
endfunc

func Test_avim_agent_picker_start_claude()
  unlet g:avim_harness
  let bin = s:FakeHarness('claude')
  let save_path = $PATH
  let $PATH = bin .. ':' .. $PATH
  call s:MakeRepo()
  call avim#Setup()
  let panels = s:Panels()
  let picker = winbufnr(panels.main)
  call win_gotoid(panels.main)
  call feedkeys("\<CR>", 'xt')
  let $PATH = save_path

  " the same window and tab now has a terminal, that runs "claude"
  call assert_equal(panels.main, s:Panels().main)
  let buf = winbufnr(panels.main)
  call assert_notequal(picker, buf)
  call assert_equal('terminal', getbufvar(buf, '&buftype'))
  call assert_false(bufexists(picker))
  call assert_equal(['Agent'], avim#TabLabels())
  " the border below it is the slim one, not a status line with the name
  call assert_equal('%=', getwinvar(panels.main, '&statusline'))
  call WaitForAssert({-> assert_match('FAKE-CLAUDE', term_getline(buf, 1))})
  call assert_match('claude', join(job_info(term_getjob(buf)).cmd, ' '))
  " a panel again: it cannot be closed, Shift+Escape gets out of the job
  call assert_equal('main', getbufvar(buf, 'avim_panel'))
  call assert_notequal('', maparg('<S-Esc>', 't'))
  call assert_fails('bwipe ' .. buf, 'EA1')
  call assert_equal(panels, s:Panels())
  " the other panels are not changed
  call assert_equal('terminal', getbufvar(winbufnr(panels.term), '&buftype'))
endfunc

func Test_avim_agent_picker_start_copilot_and_not_found()
  unlet g:avim_harness
  let bin = s:FakeHarness('copilot')
  let save_path = $PATH
  call s:MakeRepo()
  call avim#Setup()
  let panels = s:Panels()
  let picker = winbufnr(panels.main)
  call win_gotoid(panels.main)

  " not in $PATH: the choice stays, and says why
  let $PATH = bin
  call feedkeys('1', 'xt')
  call assert_equal(picker, winbufnr(panels.main))
  call assert_equal('nofile', getbufvar(picker, '&buftype'))
  call assert_match('claude was not found in \$PATH\.', join(s:PickerLines(), "\n"))
  " the message goes away when moving
  call feedkeys('j', 'xt')
  call assert_notmatch('was not found', join(s:PickerLines(), "\n"))

  let $PATH = bin .. ':' .. save_path
  call feedkeys('2', 'xt')
  let $PATH = save_path
  let buf = winbufnr(panels.main)
  call assert_equal('terminal', getbufvar(buf, '&buftype'))
  call WaitForAssert({-> assert_match('FAKE-COPILOT', term_getline(buf, 1))})
endfunc

func Test_avim_agent_picker_other()
  unlet g:avim_harness
  call s:MakeRepo()
  call avim#Setup()
  let panels = s:Panels()
  let picker = winbufnr(panels.main)
  call win_gotoid(panels.main)

  " nothing typed: nothing starts
  call feedkeys("3\<CR>", 'xt')
  call assert_equal(picker, winbufnr(panels.main))
  call feedkeys("3\<Esc>", 'xt')
  call assert_equal(picker, winbufnr(panels.main))

  " any command, as typed in a shell
  call feedkeys("3echo OTHER-$((1+2)); exec sleep 30\<CR>", 'xt')
  let buf = winbufnr(panels.main)
  call assert_equal('terminal', getbufvar(buf, '&buftype'))
  call WaitForAssert({-> assert_match('OTHER-3', term_getline(buf, 1))})
endfunc

" g:avim_harness starts a harness without asking.
func Test_avim_harness_setting()
  let g:avim_harness = 'echo PRESET-HARNESS; exec sleep 30'
  call s:MakeRepo()
  call avim#Setup()
  let panels = s:Panels()
  let buf = winbufnr(panels.main)
  call assert_equal('terminal', getbufvar(buf, '&buftype'))
  call WaitForAssert({-> assert_match('PRESET-HARNESS', term_getline(buf, 1))})
  call assert_equal(['Agent'], avim#TabLabels())
endfunc

func Test_avim_disable()
  let g:avim_disable = 1
  call avim#Start()
  call assert_equal(1, winnr('$'))
  call assert_equal('', maparg('<Tab>', 'n'))
endfunc

" The panels are for working in a terminal.  Not when the output is a pipe,
" such as in "avim | grep word", or for a script.
func Test_avim_no_panels_without_terminal()
  CheckUnix
  CheckNotGui
  " The check runs from a VimEnter autocommand that is defined after the one
  " of the plugin, "-c" commands would run before the panels were made.
  let lines =<< trim END
    autocmd VimEnter * call writefile([string(exists('g:loaded_avim')), string(winnr('$')), string(maparg('<Tab>', 'n'))], 'Xnopanels') | qall!
  END
  call writefile(lines, 'Xnopanels.vim', 'D')
  call delete('Xnopanels')
  " the output goes to a pipe, like in "avim | grep word"
  call system(GetVimProg() .. ' -u NORC -N -U NONE -i NONE --not-a-term -c "source Xnopanels.vim" 2>&1 </dev/null | cat')
  call assert_equal(['1', '1', "''"], readfile('Xnopanels'))
  call delete('Xnopanels')
endfunc

" When started in a terminal the ribbon and the panels show up.
func Test_avim_starts_in_terminal()
  CheckRunVimInTerminal
  CheckUnix
  CheckNotGui
  let buf = RunVimInTerminal('', #{rows: 24, cols: 100, wait_for_ruler: 0,
        \ cmd: GetVimProg() .. ' -u NORC -N -U NONE -i NONE --cmd "set t_u7="'})
  call WaitForAssert({-> assert_match('aVim', term_getline(buf, 1))})
  call WaitForAssert({-> assert_match('Agent', join(map(range(1, 24), {_, l -> term_getline(buf, l)}), "\n"))})
  " The cursor is in a terminal that has a shell, leave it to quit.
  call term_sendkeys(buf, "\<C-\>\<C-N>:qall!\<CR>")
  call WaitForAssert({-> assert_equal('finished', term_getstatus(buf))})
  exe buf .. 'bwipe!'
endfunc

" vim: shiftwidth=2 sts=2 expandtab

" Whatever the terminal sends, the user can choose the keys that open the
" Commit Dialog and that leave the job in a terminal.
func Test_avim_choose_keys()
  call s:MakeRepo()
  call s:MakeChanges()
  let g:avim_commit_key = '<C-G>'
  let g:avim_leave_key = ['<F9>', '<F10>']
  call avim#Setup()
  let panels = s:Panels()
  call assert_match('avim#commit#Open()', maparg('<C-G>', 'n'))
  call assert_match('avim#commit#Open()', maparg('<C-G>', 't'))
  for name in ['main', 'term']
    call win_gotoid(panels[name])
    call assert_notequal('', maparg('<F9>', 't'))
    call assert_notequal('', maparg('<F10>', 't'))
    call feedkeys('i', 'xt')
    call assert_notmatch('normal', term_getstatus(bufnr()))
    call feedkeys("\<F10>", 'xt')
    call assert_match('normal', term_getstatus(bufnr()))
  endfor
  call win_gotoid(panels.diff)
  call feedkeys("\<C-G>", 'xt')
  call assert_true(avim#commit#IsOpen())
  call feedkeys("\<Esc>", 'xt')
  call assert_false(avim#commit#IsOpen())
endfunc

" The bottom right corner tells the mode: Standard, Input or Select Mode.
func Test_avim_mode_label()
  call s:MakeRepo()
  call avim#Setup()
  let panels = s:Panels()
  " Normal mode, Terminal-Normal mode and the command line are Standard Mode
  for m in ['n', 'no', 'nov', 'nt', 'c', 'cv', 'rm', 'r', '!']
    call assert_equal(['Standard Mode', 'AvimModeStandard'], avim#ModeName(m), m)
  endfor
  " typing text: Insert, Replace and Terminal-Job mode
  for m in ['i', 'ic', 'ix', 'R', 'Rc', 'Rx', 'Rv', 't']
    call assert_equal(['Input Mode', 'AvimModeInput'], avim#ModeName(m), m)
  endfor
  " Visual and Select mode
  for m in ['v', 'V', "\<C-V>", 's', 'S', "\<C-S>"]
    call assert_equal(['Select Mode', 'AvimModeSelect'], avim#ModeName(m), m)
  endfor
  call assert_match('^%#AvimModeInput# Input Mode %#StatusLine#\(──\|--\)$', avim#ModeLabel('i'))
  " the real mode is used without an argument
  call win_gotoid(panels.diff)
  call assert_equal('Standard Mode', avim#ModeName()[0])
  " in Insert mode and in Visual mode
  let g:modes = []
  setlocal modifiable
  call feedkeys("i\<C-R>=execute('call add(g:modes, avim#ModeName()[0] .. avim#ModeLabel())')\<CR>\<Esc>", 'xt')
  xnoremap <buffer> <F8> <Cmd>call add(g:modes, avim#ModeName()[0] .. avim#ModeLabel())<CR><Esc>
  call feedkeys("V\<F8>", 'xt')
  setlocal nomodifiable
  call assert_match('^Input Mode.*Input Mode', g:modes[0])
  call assert_match('^Select Mode.*Select Mode', g:modes[1])
  " back in Standard Mode, also for the status line
  call assert_match('Standard Mode', avim#ModeLabel())
  unlet g:modes
  " the label is in the status line of the Built-In Terminal, in the corner
  call assert_equal('%=%{%avim#ModeLabel()%}', getwinvar(panels.term, '&statusline'))
  " colors: green like the ribbon, red and blue
  call assert_match('guifg=#b7c83d', execute('hi AvimModeStandard'))
  call assert_match('guifg=#ff2b2b', execute('hi AvimModeInput'))
  call assert_match('guifg=#2b7bff', execute('hi AvimModeSelect'))
  " the status line is redrawn when the mode changes
  call assert_true(exists('#avim#ModeChanged'))
endfunc

" The files of the command line are tabs of the Main Panel, the first one is
" shown with the cursor where "+cmd" put it.  The layout used to replace them.
func Test_avim_files_on_command_line()
  CheckRunVimInTerminal
  CheckUnix
  CheckNotGui
  call writefile(['first one', 'second line', 'third'], 'Xargs1.txt', 'D')
  call writefile(['other file'], 'Xargs2.txt', 'D')
  call delete('Xargs.out')
  let buf = RunVimInTerminal('', #{rows: 24, cols: 100, wait_for_ruler: 0,
        \ cmd: GetVimProg() .. ' -u NORC -N -U NONE -i NONE --cmd "set t_u7="'
        \ .. ' --cmd "filetype on" --cmd "let g:avim_harness = &shell" +2 Xargs1.txt Xargs2.txt'})
  let Screen = {-> join(map(range(1, 24), {_, l -> term_getline(buf, l)}), "\n")}
  call WaitForAssert({-> assert_match('Agent .*Xargs1.txt .*Xargs2.txt', Screen())})
  call WaitForAssert({-> assert_match('second line', Screen())})
  call term_sendkeys(buf, ":call writefile([line('.') .. ' ' .. expand('%:t') .. ' ' .. &filetype], 'Xargs.out')\<CR>")
  call WaitForAssert({-> assert_equal(['2 Xargs1.txt text'],
        \ filereadable('Xargs.out') ? readfile('Xargs.out') : [])})
  call term_sendkeys(buf, ":qall!\<CR>")
  call WaitForAssert({-> assert_equal('finished', term_getstatus(buf))})
  exe buf .. 'bwipe!'
  call delete('Xargs.out')
endfunc

" The File Explorer reads the disk, it is only drawn when it is shown.
func Test_avim_file_explorer_not_drawn_when_hidden()
  call s:MakeRepo()
  call avim#Setup()
  let panels = s:Panels()
  call win_gotoid(panels.diff)
  call feedkeys(' f', 'xt')
  call assert_match('a.txt', join(s:DiffLines(), "\n"))
  call feedkeys(' d', 'xt')
  let files = bufnr('File Explorer')
  call writefile(['new'], 'Xhidden.txt')
  call avim#AfterGit()
  call assert_notmatch('Xhidden.txt', join(getbufline(files, 1, '$'), "\n"))
  " it is up to date when it is shown again
  call feedkeys(' f', 'xt')
  call assert_match('Xhidden.txt', join(getbufline(files, 1, '$'), "\n"))
  call delete('Xhidden.txt')
endfunc

" git quotes names with a tab, a line break, a quote or a backslash.
func Test_avim_parse_git_quoted_names()
  let status = [
        \ '## main',
        \ ' M "tab\there.txt"',
        \ ' M "quo\"te.txt"',
        \ ' M "back\\slash.txt"',
        \ ' M "line\nbreak.txt"',
        \ ' M plain.txt']
  let data = avim#ParseGit(status, [])
  call assert_equal(["tab\there.txt", 'quo"te.txt', 'back\slash.txt',
        \ "line\nbreak.txt", 'plain.txt'], map(copy(data.tracked), {_, f -> f.path}))
endfunc

" When the job of the Agent ends the choice of a harness comes back, with what
" the job said, so that the panel is not a dead terminal for good.
func Test_avim_agent_ends()
  let g:avim_harness = 'echo AGENT-SAID-BYE; exit 3'
  call s:MakeRepo()
  call avim#Setup()
  let panels = s:Panels()
  call WaitForAssert({-> assert_match('Choose the agent harness',
        \ join(getbufline(winbufnr(panels.main), 1, '$'), "\n"))})
  let text = join(getbufline(winbufnr(panels.main), 1, '$'), "\n")
  call assert_match('The agent ended (exit status 3): AGENT-SAID-BYE', text)
  call assert_equal('nofile', getbufvar(winbufnr(panels.main), '&buftype'))
  call assert_equal(['Agent'], avim#TabLabels())
  " the panels are all still there
  call assert_equal(panels, s:Panels())
endfunc

" A shell that ends right after it was started is not started again, that
" would never stop.
func Test_avim_builtin_terminal_not_restarted_at_once()
  call s:MakeRepo()
  call avim#Setup()
  let panels = s:Panels()
  let termbuf = winbufnr(panels.term)
  call term_sendkeys(termbuf, "exit\<CR>")
  call WaitForAssert({-> assert_equal('finished', term_getstatus(termbuf))})
  sleep 300m
  call assert_equal(termbuf, winbufnr(panels.term))
endfunc

" The shell of the Built-In Terminal is started again when it ends.
func Test_avim_builtin_terminal_restarts()
  call s:MakeRepo()
  call avim#Setup()
  let panels = s:Panels()
  let termbuf = winbufnr(panels.term)
  sleep 3200m
  call term_sendkeys(termbuf, "exit\<CR>")
  call WaitForAssert({-> assert_notequal(termbuf, winbufnr(panels.term))})
  let newbuf = winbufnr(panels.term)
  call assert_match('^running', term_getstatus(newbuf))
  call assert_false(bufexists(termbuf))
  call assert_equal(panels, s:Panels())
  call assert_equal(1, getwinvar(panels.term, '&winfixheight'))
  call assert_match('ModeLabel', getwinvar(panels.term, '&statusline'))
endfunc

" Without the panels there is nothing to toggle.
func Test_avim_terminal_toggle_no_panels()
  let out = 'Xtoggle_out'
  call system([GetVimProg(), '-u', 'NONE', '-U', 'NONE', '-i', 'NONE', '-es',
        \ '-c', 'toggleterminal', '-c', 'tt',
        \ '-c', 'call writefile(split(execute("messages"), "\n"), "' .. out .. '")',
        \ '-c', 'qa!'])
  call assert_equal(['aVim: there are no panels', 'aVim: there are no panels'],
        \ filter(readfile(out), 'v:val =~ "aVim"'))
  call delete(out)
endfunc

" :toggleterminal hides the Built-In Terminal and shows it again.
" The shell keeps running.  <Space>t does the same.
func Test_avim_terminal_toggle()
  call avim#Setup()
  let panels = s:Panels()
  let termbuf = winbufnr(panels.term)
  let height = winheight(panels.term)
  let agent = winbufnr(panels.main)
  call win_gotoid(panels.diff)

  " A command of Vim, with no capitals.  There are no others.
  call assert_equal(2, exists(':toggleterminal'))
  call assert_equal(2, exists(':tt'))
  call assert_equal('toggleterminal', fullcommand('tog'))
  call assert_equal('toggleterminal', fullcommand('toggleterminal'))
  call assert_equal('tt', fullcommand('tt'))
  call assert_equal('topleft', fullcommand('to'))
  call assert_equal('topleft', fullcommand('topleft'))
  call assert_equal('t', fullcommand('t'))
  call assert_equal('tab', fullcommand('tab'))
  call assert_equal('tag', fullcommand('tag'))
  call assert_equal('tcd', fullcommand('tcd'))
  call assert_equal('terminal', fullcommand('terminal'))
  call assert_equal('', fullcommand('ToggleTerminal'))
  call assert_equal('', fullcommand('toggleTerminal'))
  call assert_equal('', fullcommand('TT'))
  call assert_equal(0, exists(':ToggleTerminal'))
  call assert_equal(0, exists(':HideTerminal'))
  call assert_equal(0, exists(':ShowTerminal'))
  call assert_fails('ToggleTerminal', 'E492:')
  call assert_match('ToggleTerminal()', maparg('<Space>t', 'n'))
  for key in ['<F27>', '<F28>', '<F29>', '<C-S-T>', '<C-T>']
    call assert_equal('', maparg(key, 'n'), key)
    call assert_equal('', maparg(key, 't'), key)
  endfor
  " Enter is not mapped, the command is not rewritten.
  call assert_equal('', maparg('<CR>', 'c'))
  call assert_equal('', maparg('tt', 'c', 1))

  " from another panel: hide, and stay there
  call avim#HideTerminal()
  call assert_equal(panels.diff, win_getid())
  call assert_equal(0, win_id2win(panels.term))
  call assert_equal(2, len(winlayout()[1][1][1]))
  call assert_match('^running', term_getstatus(termbuf))
  call assert_equal('run', job_status(term_getjob(termbuf)))
  call assert_equal('term', getbufvar(termbuf, 'avim_panel'))
  call assert_fails('bwipeout! ' .. termbuf, 'EA1:')
  call assert_match('ModeLabel', getwinvar(panels.main, '&statusline'))

  " already hidden: nothing moves
  let stayed = win_getid()
  let layout = winlayout()
  call avim#HideTerminal()
  call assert_equal(stayed, win_getid())
  call assert_equal(layout, winlayout())

  " <Tab> skips the hidden terminal: Diff Explorer, Main Panel, and back
  call feedkeys("\<Tab>", 'xt')
  call assert_equal('main', s:Panel())
  call feedkeys("\<Tab>", 'xt')
  call assert_equal('diff', s:Panel())

  " the hidden shell still runs the command.  A one-row terminal scrolls the
  " output off the screen, so the proof is a file the shell writes.
  call delete('Xavim-hidden')
  call term_sendkeys(termbuf, "echo AVIM-HIDDEN-OK > Xavim-hidden\<CR>")
  call WaitForAssert({-> assert_true(filereadable('Xavim-hidden'))})
  call assert_equal(['AVIM-HIDDEN-OK'], readfile('Xavim-hidden'))
  call delete('Xavim-hidden')

  " show the same shell, at the same height, and stay there
  call win_gotoid(panels.diff)
  call avim#ShowTerminal()
  call assert_equal(panels.diff, win_getid())
  call avim#Goto('term')
  call assert_equal('term', s:Panel())
  call assert_equal(termbuf, bufnr())
  call assert_equal(height, winheight(0))
  call assert_equal(1, &winfixheight)
  call assert_match('ModeLabel', &statusline)
  call assert_equal('%=', getwinvar(panels.main, '&statusline'))
  call assert_equal(3, len(winlayout()[1][1][1]))
  call assert_match('^running', term_getstatus(termbuf))
  let shown = win_getid()

  " already shown: the cursor stays, this is not "go to the terminal"
  let stayed = win_getid()
  let layout = winlayout()
  call avim#ShowTerminal()
  call assert_equal(stayed, win_getid())
  call assert_equal(layout, winlayout())

  " hiding from the terminal returns to the Main Panel, in Terminal-Normal
  " mode, so the next command is not typed into the Agent
  call avim#HideTerminal()
  call assert_equal(panels.main, win_getid())
  call assert_equal(0, win_id2win(shown))
  call assert_match('^running', term_getstatus(termbuf))
  call assert_match('normal', term_getstatus(agent))

  " :tt from another panel hides.  The next :tt shows.  The cursor stays.
  " History keeps what was typed.  :stopinsert is not this command.
  call win_gotoid(panels.diff)
  call avim#ShowTerminal()
  call assert_equal(panels.diff, win_getid())
  call feedkeys(":tt\<CR>", 'xt')
  call assert_equal('tt', histget('cmd', -1))
  call assert_equal(panels.diff, win_getid())
  call assert_equal(2, len(winlayout()[1][1][1]))
  call feedkeys(":tt\<CR>", 'xt')
  call assert_equal('tt', histget('cmd', -1))
  call assert_equal(panels.diff, win_getid())
  call assert_equal(termbuf, winbufnr(s:Panels().term))
  call avim#Goto('term')
  let g:avim_tt_bar = 0
  call feedkeys(":tt | let g:avim_tt_bar = 1\<CR>", 'xt')
  call assert_equal(1, g:avim_tt_bar)
  call assert_equal(panels.main, win_getid())
  call assert_equal(2, len(winlayout()[1][1][1]))
  unlet g:avim_tt_bar
  call feedkeys(":tt\<CR>", 'xt')
  call assert_equal(panels.main, win_getid())
  call avim#Goto('term')
  call assert_equal(termbuf, bufnr())
  call feedkeys(":stopinsert\<CR>", 'xt')
  call assert_equal('stopinsert', histget('cmd', -1))
  call assert_equal('term', s:Panel())
  call assert_equal(termbuf, bufnr())

  " :toggleterminal is the same command.  From the terminal, the cursor
  " goes to the Main Panel.  The next one shows the same shell.
  call feedkeys(":toggleterminal\<CR>", 'xt')
  call assert_equal('toggleterminal', histget('cmd', -1))
  call assert_equal(panels.main, win_getid())
  call assert_match('^running', term_getstatus(termbuf))
  call assert_match('normal', term_getstatus(agent))
  call feedkeys(":toggleterminal\<CR>", 'xt')
  call assert_equal('toggleterminal', histget('cmd', -1))
  call assert_equal(panels.main, win_getid())
  call assert_equal(termbuf, winbufnr(s:Panels().term))

  " Toggling never puts the Agent in a second window, and the bottom window
  " is always the original shell.
  let agent_job = term_getjob(agent)
  for i in range(6)
    call feedkeys(":tt\<CR>", 'xt')
    call assert_equal(1, len(win_findbuf(agent)), 'toggle ' .. i)
    call assert_equal('main', getbufvar(agent, 'avim_panel'), 'toggle ' .. i)
    call assert_equal(agent_job, term_getjob(agent))
    call assert_equal('run', job_status(agent_job))
    call assert_equal('run', job_status(term_getjob(termbuf)))
    if i % 2 == 0
      call assert_equal(2, len(winlayout()[1][1][1]))
      call assert_equal(0, len(win_findbuf(termbuf)))
    else
      call assert_equal(3, len(winlayout()[1][1][1]))
      call assert_equal(termbuf, winbufnr(s:Panels().term))
      call assert_equal(1, len(win_findbuf(termbuf)))
      call assert_equal('term', getbufvar(termbuf, 'avim_panel'))
    endif
  endfor
endfunc

" Showing the terminal used to :split the Main Panel.  The new window showed
" the Agent, then 'bufhidden' wipe killed that job while the Main Panel still
" displayed it.  The same wipe hit a file open in the Main Panel.
func Test_avim_terminal_toggle_keeps_the_agent()
  call avim#Setup()
  let panels = s:Panels()
  let agent = winbufnr(panels.main)
  let termbuf = winbufnr(panels.term)
  let job = term_getjob(agent)
  call assert_equal('run', job_status(job))
  let agent_hidden = getbufvar(agent, '&bufhidden')
  let agent_listed = getbufvar(agent, '&buflisted')
  call assert_notequal('wipe', agent_hidden)

  call win_gotoid(panels.diff)
  call avim#HideTerminal()
  call assert_equal(0, win_id2win(panels.term))
  call assert_equal(2, len(winlayout()[1][1][1]))
  let main = winlayout()[1][1][1][1][1]
  call assert_equal(agent, winbufnr(main))
  call assert_equal(1, len(win_findbuf(agent)))
  call assert_equal(job, term_getjob(agent))
  call assert_equal('run', job_status(job))
  call assert_equal(agent_hidden, getbufvar(agent, '&bufhidden'))
  call assert_equal(agent_listed, getbufvar(agent, '&buflisted'))
  " The terminal size follows the window on redraw.  That is what the user
  " sees, and what tells the Agent its new height.
  redraw
  call assert_equal(winheight(main), term_getsize(agent)[0])

  call avim#ShowTerminal()
  call avim#Goto('term')
  call assert_equal('term', s:Panel())
  call assert_equal(termbuf, bufnr())
  let panels = s:Panels()
  call assert_equal(agent, winbufnr(panels.main))
  call assert_equal(1, len(win_findbuf(agent)))
  call assert_equal(1, len(win_findbuf(termbuf)))
  call assert_equal(job, term_getjob(agent))
  call assert_equal('run', job_status(job))
  call assert_match('^running', term_getstatus(agent))
  call assert_equal(agent_hidden, getbufvar(agent, '&bufhidden'))
  call assert_equal(agent_listed, getbufvar(agent, '&buflisted'))
  redraw
  call assert_equal(winheight(panels.main), term_getsize(agent)[0])
  call assert_equal(winheight(panels.term), term_getsize(termbuf)[0])
  call assert_equal('hide', getbufvar(termbuf, '&bufhidden'))

  " Several hides and shows keep a single Agent window and the same shell.
  for i in range(4)
    call avim#HideTerminal()
    call assert_equal(1, len(win_findbuf(agent)))
    call assert_equal('main', getbufvar(agent, 'avim_panel'))
    call assert_equal(0, len(win_findbuf(termbuf)))
    call avim#ShowTerminal()
    call avim#Goto('term')
    call assert_equal('term', s:Panel())
    call assert_equal(termbuf, bufnr())
    call assert_equal(1, len(win_findbuf(agent)))
    call assert_equal(1, len(win_findbuf(termbuf)))
    call assert_equal('main', getbufvar(agent, 'avim_panel'))
    call assert_equal('term', getbufvar(termbuf, 'avim_panel'))
    call assert_equal('run', job_status(job))
  endfor

  " Hiding from the terminal lands in the Agent in Terminal-Normal mode, so
  " the next command is not input to the Agent.
  call avim#HideTerminal()
  call assert_equal(panels.main, win_getid())
  call assert_match('normal', term_getstatus(agent))
  call avim#ShowTerminal()
  call avim#Goto('term')
  call assert_equal('term', s:Panel())
  call assert_equal(termbuf, bufnr())
  call assert_equal(job, term_getjob(agent))
  call assert_equal('run', job_status(job))
  redraw
  call assert_equal(winheight(s:Panels().main), term_getsize(agent)[0])

  " a file open in the Main Panel is not wiped, and the hidden Agent keeps
  " running.  'D' removes the file when this function returns.
  call writefile(['alpha', 'beta'], 'Xavim-agent-file.txt', 'D')
  call avim#OpenFile('Xavim-agent-file.txt')
  let file = bufnr('Xavim-agent-file.txt')
  call assert_equal(file, winbufnr(s:Panels().main))
  call assert_equal(['alpha', 'beta'], getbufline(file, 1, '$'))
  let file_hidden = getbufvar(file, '&bufhidden')
  call assert_notequal('wipe', file_hidden)
  call win_gotoid(s:Panels().diff)
  call avim#HideTerminal()
  call avim#ShowTerminal()
  call avim#Goto('term')
  call assert_equal('term', s:Panel())
  let panels = s:Panels()
  call assert_equal(file, winbufnr(panels.main))
  call assert_equal(['alpha', 'beta'], getbufline(file, 1, '$'))
  call assert_equal(file_hidden, getbufvar(file, '&bufhidden'))
  call assert_equal(1, getbufvar(file, '&buflisted'))
  call assert_equal(0, len(win_findbuf(agent)))
  call assert_equal(job, term_getjob(agent))
  call assert_equal('run', job_status(job))
  call assert_equal(agent_hidden, getbufvar(agent, '&bufhidden'))
  call assert_match('^running', term_getstatus(agent))
  call assert_true(term_getsize(agent)[0] > 0)
  call assert_equal('', getbufvar(file, '&buftype'))
  call assert_equal(1, len(win_findbuf(termbuf)))
  call assert_equal(winheight(panels.term), term_getsize(termbuf)[0])

  " 'switchbuf' must not open the shell in another window or tab.
  set switchbuf=usetab,split
  try
    call win_gotoid(s:Panels().diff)
    call avim#HideTerminal()
    call avim#ShowTerminal()
    call avim#Goto('term')
    call assert_equal('term', s:Panel())
    call assert_equal(termbuf, bufnr())
    call assert_equal(1, len(win_findbuf(termbuf)))
    call assert_equal(1, tabpagenr('$'))
    call assert_equal(job, term_getjob(agent))
  finally
    set switchbuf&
  endtry
endfunc

" A shell that ends while the terminal is hidden is started again, and the
" new shell is what showing the terminal displays.
func Test_avim_terminal_restarts_while_hidden()
  call avim#Setup()
  let panels = s:Panels()
  let termbuf = winbufnr(panels.term)
  sleep 3200m
  call win_gotoid(panels.diff)
  call avim#HideTerminal()
  call assert_equal(panels.diff, win_getid())
  call term_sendkeys(termbuf, "exit\<CR>")
  call WaitForAssert({-> assert_false(bufexists(termbuf))})
  call avim#ShowTerminal()
  call avim#Goto('term')
  call assert_equal('term', s:Panel())
  call assert_notequal(termbuf, bufnr())
  call assert_match('^running', term_getstatus(bufnr()))
  call assert_equal(1, &winfixheight)
  call assert_match('ModeLabel', &statusline)
endfunc

" The visible buffer fills the window: a short snapshot would leave "~" below
" it.  "row" is the 1-based row the painter writes on that line.
func s:AssertAgentFills(agent, job)
  call assert_equal(a:agent, bufnr())
  call assert_match('normal', term_getstatus(a:agent))
  call assert_equal(winheight(0), term_getsize(a:agent)[0])
  call assert_equal(line('w0') + winheight(0) - 1, line('w$'))
  call assert_match('^R0001', getline(line('w0')))
  call assert_match('^R' .. printf('%04d', winheight(0)),
        \ getline(line('w0') + winheight(0) - 1))
  call assert_equal(a:job, term_getjob(a:agent))
  call assert_equal('run', job_status(a:job))
endfunc

" Collapsing the terminal used to grow the Main Panel around a snapshot of the
" old height, so the rows below it were "~".  The program is resized and
" redrawn to the new height, on the way down and on the way back up.
func Test_avim_terminal_redraws_the_agent()
  CheckExecutable python3
  let script = 'Xavim-paint.py'
  call writefile([
        \ 'import os, signal, sys',
        \ 'def paint(*_a):',
        \ '    try:',
        \ '        size = os.get_terminal_size()',
        \ '    except OSError:',
        \ '        return',
        \ '    rows, cols = size.lines, size.columns',
        \ '    if rows < 1 or cols < 2:',
        \ '        return',
        \ '    width = cols - 1',
        \ '    parts = []',
        \ '    for r in range(1, rows + 1):',
        \ '        text = "R%04d" % r',
        \ '        if len(text) < width:',
        \ '            text = text + (" " * (width - len(text)))',
        \ '        else:',
        \ '            text = text[:width]',
        \ '        parts.append("\033[%d;1H%s" % (r, text))',
        \ '    parts.append("\033[%d;1H" % rows)',
        \ '    sys.stdout.write("".join(parts))',
        \ '    sys.stdout.flush()',
        \ 'signal.signal(signal.SIGWINCH, paint)',
        \ 'paint()',
        \ 'while True:',
        \ '    signal.pause()',
        \ ], script, 'D')
  let g:avim_harness = 'python3 -u ' .. shellescape(script)
  call avim#Setup()
  let agent = bufnr()
  call assert_equal('main', s:Panel())
  call assert_match('^running', term_getstatus(agent))
  call assert_notmatch('normal', term_getstatus(agent))
  let job = term_getjob(agent)
  redraw
  call WaitForAssert({-> assert_match('^R' .. printf('%04d', winheight(0)), term_getline(bufnr(), winheight(0)))})

  " Freeze on the old height.  That is the state that used to be resized.
  call feedkeys("\<C-\>\<C-N>", 'xt')
  call assert_match('normal', term_getstatus(agent))
  call assert_equal(line('w0') + winheight(0) - 1, line('w$'))

  call avim#HideTerminal()
  call s:AssertAgentFills(agent, job)

  let main = win_getid()
  " With the cursor in the Agent it stays there, on the new screen.
  call avim#ShowTerminal()
  call assert_equal(main, win_getid())
  call s:AssertAgentFills(agent, job)

  " From the terminal the program keeps running.
  call avim#Goto('term')
  call assert_notmatch('normal', term_getstatus(agent))
  let mainh = winheight(main)
  call WaitForAssert({-> assert_equal(mainh, term_getsize(agent)[0])})
  call WaitForAssert({-> assert_match('^R' .. printf('%04d', mainh), term_getline(agent, mainh))})

  " Hiding from the terminal freezes the Agent on the tall screen.
  call avim#HideTerminal()
  call assert_equal(main, win_getid())
  call s:AssertAgentFills(agent, job)
endfunc

" A terminal is as wide as its window, also when files have line numbers.
func Test_avim_terminal_panels_have_no_line_numbers()
  set number relativenumber list signcolumn=yes foldcolumn=2
  try
    call writefile(['alpha'], 'Xavim-number.txt', 'D')
    call avim#Setup()
    let panels = s:Panels()
    for name in ['main', 'term']
      call assert_equal(0, getwininfo(panels[name])[0].textoff, name)
      call assert_equal(0, getwinvar(panels[name], '&list'), name)
    endfor
    " also after a file was in the window
    call avim#OpenFile('Xavim-number.txt')
    call assert_equal(1, getwinvar(panels.main, '&number'))
    call avim#NextTab()
    call assert_equal(['Agent', 'terminal'], [avim#TabLabels()[0], &buftype])
    call assert_equal(0, getwininfo(panels.main)[0].textoff)
    " and when it is shown again below a file
    call avim#OpenFile('Xavim-number.txt')
    call avim#HideTerminal()
    call avim#ShowTerminal()
    call assert_equal(0, getwininfo(s:Panels().term)[0].textoff)
  finally
    set number& relativenumber& list& signcolumn& foldcolumn&
  endtry
endfunc

" The harness is started when its panel has its size.  It used to be started in
" the whole window, and to draw for that until the first redraw.
func Test_avim_agent_starts_with_the_size_of_the_panel()
  let g:sizes = []
  augroup avim_test_size
    autocmd!
    autocmd TerminalWinOpen * call add(g:sizes, [win_getid(), term_getsize(bufnr())])
  augroup END
  try
    call avim#Setup()
    let main = s:Panels().main
    let sizes = filter(copy(g:sizes), {_, s -> s[0] == main})
    call assert_equal([[main, [winheight(main), winwidth(main)]]], sizes)
  finally
    autocmd! avim_test_size
    augroup! avim_test_size
    unlet g:sizes
  endtry
endfunc

" A split of a file in the Main Panel is the user's window.  Showing the
" terminal closes a second Agent, and must not close this.
func Test_avim_terminal_show_keeps_a_file_split()
  call writefile(['alpha', 'beta'], 'Xavim-split.txt', 'D')
  call avim#Setup()
  let panels = s:Panels()
  let termbuf = winbufnr(panels.term)
  call avim#OpenFile('Xavim-split.txt')
  let file = bufnr('Xavim-split.txt')
  call win_gotoid(panels.main)
  split
  let extra = win_getid()
  call assert_equal(file, winbufnr(extra))
  call assert_notequal(panels.main, extra)
  call win_gotoid(panels.diff)
  call avim#HideTerminal()
  call avim#ShowTerminal()
  call avim#Goto('term')
  call assert_equal('term', s:Panel())
  call assert_equal(termbuf, bufnr())
  call assert_true(win_id2win(extra) > 0)
  call assert_equal(file, winbufnr(extra))
  call assert_equal(file, winbufnr(panels.main))
  call assert_equal(['alpha', 'beta'], getbufline(file, 1, '$'))
  call win_gotoid(extra)
  close
endfunc

" The height remembered from a tall screen must not reduce the Main Panel to
" a single line when the window is shorter.  The same limit applies on
" Linux, macOS and Windows.
func Test_avim_terminal_height_leaves_the_main_panel()
  call avim#Setup()
  let panels = s:Panels()
  let main = panels.main
  let term = panels.term
  call win_gotoid(term)
  execute 'resize' (winheight(main) + winheight(term) - 1)
  call assert_true(winheight(main) <= &winminheight + 1)
  call avim#HideTerminal()
  let save_lines = &lines
  try
    set lines=18
    let room = winheight(main)
    call avim#ShowTerminal()
    call avim#Goto('term')
    call assert_equal('term', s:Panel())
    call assert_true(winheight(0) >= 1)
    call assert_true(winheight(main) >= 3 || winheight(main) >= room)
    call assert_true(winheight(main) + winheight(0) <= room)
  finally
    let &lines = save_lines
  endtry
endfunc

" Text that is pasted in the message of the commit dialog can come as one key
" with a line break in it, which must not end up in the message.
func Test_avim_commit_dialog_message_control_characters()
  call s:SkipSmallScreen()
  call s:MakeChanges()
  call avim#Setup()
  call win_gotoid(s:Panels().diff)
  call avim#commit#Open()
  call feedkeys("\<Tab>", 'xt')
  let id = avim#commit#Popup()
  call call(popup_getoptions(id).filter, [id, "ab\r\ncd\x01"])
  call avim#commit#Render()
  call assert_equal('abcd', s:Dlg()[8])
  call feedkeys("\<Esc>", 'xt')
endfunc

" Colors {{{1

" The groups that use a color of the palette of the terminal (the first 16 of
" them, which a terminal theme changes), or a name that is not a number.
func s:TerminalPaletteGroups(pattern = '')
  let found = []
  for hl in hlget()
    if hl.name !~ a:pattern
      continue
    endif
    for key in ['ctermfg', 'ctermbg']
      if has_key(hl, key) && (hl[key] !~ '^\d\+$' || str2nr(hl[key]) < 16)
        call add(found, hl.name .. ' ' .. key .. '=' .. hl[key])
      endif
    endfor
  endfor
  return found
endfunc

" Back to the colors that the other tests expect.
func s:ResetColors()
  colorscheme default
  unlet! g:colors_name g:terminal_ansi_colors
  silent! autocmd! avim_colors
  set background&
endfunc

" The names of the environment variables that tell the terminal, and their
" values, to be able to put them back.
let s:env_names = ['COLORTERM', 'TERM', 'TERM_PROGRAM', 'TMUX', 'STY',
      \ 'WT_SESSION', 'KITTY_WINDOW_ID', 'KONSOLE_VERSION', 'WEZTERM_EXECUTABLE',
      \ 'GHOSTTY_RESOURCES_DIR', 'VTE_VERSION']

func s:SaveEnv()
  return map(copy(s:env_names), {_, n -> [n, getenv(n)]})
endfunc

func s:RestoreEnv(saved)
  for [name, value] in a:saved
    call setenv(name, value)
  endfor
endfunc

" The "avim" color scheme and the groups of the panels never use a color of
" the palette of the terminal, which a terminal theme changes.  Only the
" colors with an index of 16 or more, or RGB values, stay as they are.
func Test_avim_colors_are_not_the_terminal_palette()
  colorscheme avim
  call assert_equal('avim', g:colors_name)
  call assert_equal('dark', &background)
  call avim#colors#DefineUI()
  call assert_equal([], s:TerminalPaletteGroups())

  " The text has colors of its own, also in the terminal without RGB colors.
  let normal = hlget('Normal')[0]
  call assert_equal('#16181d', normal.guibg)
  call assert_equal('#abb2bf', normal.guifg)
  call assert_equal('234', normal.ctermbg)
  call assert_equal('249', normal.ctermfg)
  " language keywords are the Keyword color of Visual Studio's dark theme
  let statement = hlget('Statement')[0]
  call assert_equal('#569cd6', statement.guifg)
  call assert_equal('74', statement.ctermfg)
  " the ribbon and the borders are the green of aVim
  call assert_equal('#b7c83d', hlget('AvimRibbon')[0].guibg)
  call assert_equal('149', hlget('AvimRibbon')[0].ctermbg)
  call assert_equal('149', hlget('StatusLine')[0].ctermfg)
  call assert_equal('149', hlget('VertSplit')[0].ctermfg)
  call assert_equal('149', hlget('AvimModeStandard')[0].ctermfg)

  " the colors of the Built-In Terminal
  call assert_equal(16, len(g:terminal_ansi_colors))
  call assert_equal(['#1e2127', '#e06c75'], g:terminal_ansi_colors[:1])
  call assert_equal('Normal', hlget('Terminal')[0].linksto)

  call s:ResetColors()
endfunc

" The colors of the panels stay the same after another color scheme was
" loaded, and none of them is a color that a terminal theme changes.
func Test_avim_panel_colors_after_colorscheme()
  call avim#Setup()
  for name in ['desert', 'avim', 'default']
    exe 'colorscheme' name
    call assert_equal([], s:TerminalPaletteGroups('^\(Avim\|StatusLine\|VertSplit\|TabLine\)'), name)
    call assert_equal('149', hlget('StatusLineNC')[0].ctermfg, name)
    call assert_equal('149', hlget('TabLineFill')[0].ctermbg, name)
    call assert_equal('149', hlget('AvimTabActive')[0].ctermfg, name)
    call assert_equal('196', hlget('AvimModeInput')[0].ctermfg, name)
    call assert_equal('33', hlget('AvimModeSelect')[0].ctermfg, name)
  endfor
  call s:ResetColors()
endfunc

" The Built-In Terminal only gets the colors of the scheme when the user has
" no list of their own, and not after another scheme was loaded.
func Test_avim_terminal_ansi_colors()
  let mine = repeat(['#123456'], 16)
  let g:terminal_ansi_colors = mine
  colorscheme avim
  call assert_equal(mine, g:terminal_ansi_colors)
  call s:ResetColors()

  colorscheme avim
  call assert_equal(16, len(g:terminal_ansi_colors))
  call assert_notequal(mine, g:terminal_ansi_colors)
  " reloaded, for instance when 'background' changes
  colorscheme avim
  call assert_equal('#1e2127', g:terminal_ansi_colors[0])
  " another scheme does not get the list of this one
  colorscheme default
  call assert_false(exists('g:terminal_ansi_colors'))
  call s:ResetColors()
endfunc

" Terminals that are known to draw 24-bit colors, and the ones that are not or
" that are not known.
func Test_avim_true_color_terminal()
  let yes = [
        \ {'COLORTERM': 'truecolor', 'TERM': 'xterm-256color'},
        \ {'COLORTERM': '24bit'},
        \ {'COLORTERM': 'TrueColor'},
        \ {'TERM': 'xterm-256color', 'TERM_PROGRAM': 'ghostty'},
        \ {'TERM': 'xterm-ghostty'},
        \ {'TERM': 'xterm-kitty'},
        \ {'TERM': 'alacritty'},
        \ {'TERM': 'wezterm'},
        \ {'TERM': 'foot'},
        \ {'TERM': 'xterm-direct'},
        \ {'TERM': 'xterm-256color', 'TERM_PROGRAM': 'iTerm.app'},
        \ {'TERM': 'xterm-256color', 'TERM_PROGRAM': 'WezTerm'},
        \ {'TERM': 'xterm-256color', 'TERM_PROGRAM': 'vscode'},
        \ {'TERM': 'xterm-256color', 'WT_SESSION': 'a-b-c'},
        \ {'TERM': 'xterm-256color', 'KITTY_WINDOW_ID': '1'},
        \ {'TERM': 'xterm-256color', 'KONSOLE_VERSION': '230804'},
        \ {'TERM': 'xterm-256color', 'WEZTERM_EXECUTABLE': '/usr/bin/wezterm'},
        \ {'TERM': 'xterm-256color', 'GHOSTTY_RESOURCES_DIR': '/usr/share/ghostty'},
        \ {'TERM': 'xterm-256color', 'VTE_VERSION': '7603'},
        \ {'TERM': 'screen-256color', 'TMUX': '/tmp/tmux-1/default,1,0', 'COLORTERM': 'truecolor'},
        \ {'TERM': 'tmux-direct', 'TMUX': '/tmp/tmux-1/default,1,0'},
        \ ]
  for env in yes
    call assert_true(avim#colors#TrueColorTerminal(env), string(env))
  endfor

  let no = [
        \ {},
        \ {'TERM': 'xterm-256color'},
        \ {'TERM': 'xterm'},
        \ {'TERM': 'xterm-256color', 'VTE_VERSION': '3000'},
        \ {'TERM': 'xterm-256color', 'COLORTERM': 'yes'},
        \ {'TERM': 'xterm-256color', 'TERM_PROGRAM': 'Apple_Terminal'},
        \ {'TERM': 'xterm-256color', 'TERM_PROGRAM': 'Apple_Terminal', 'COLORTERM': 'truecolor'},
        \ {'TERM': 'linux', 'COLORTERM': 'truecolor'},
        \ {'TERM': 'dumb', 'COLORTERM': 'truecolor'},
        \ {'TERM': 'vt100', 'COLORTERM': 'truecolor'},
        \ {'TERM': 'rxvt-unicode-256color', 'COLORTERM': 'truecolor'},
        \ {'TERM': 'screen-256color', 'STY': '1234.pts-0.host', 'COLORTERM': 'truecolor'},
        \ {'TERM': 'screen', 'STY': '1234.pts-0.host'},
        \ {'TERM': 'tmux-256color', 'TMUX': '/tmp/tmux-1/default,1,0'},
        \ {'TERM': 'tmux-256color', 'TMUX': '/tmp/tmux-1/default,1,0', 'TERM_PROGRAM': 'ghostty'},
        \ {'TERM': 'tmux-256color', 'TMUX': '/tmp/tmux-1/default,1,0', 'WT_SESSION': 'a-b-c'},
        \ ]
  for env in no
    call assert_false(avim#colors#TrueColorTerminal(env), string(env))
  endfor
endfunc

" g:avim_termguicolors "on" and "off", and a 'termguicolors' that the user
" set is left alone.
func Test_avim_true_color_option()
  CheckFeature termguicolors
  CheckNotGui
  let saved = s:SaveEnv()
  call setenv('TERM', 'xterm-256color')
  call setenv('COLORTERM', 'truecolor')
  try
    set notermguicolors
    let g:avim_termguicolors = 'off'
    call avim#colors#SetupTrueColor()
    call assert_false(&termguicolors)

    let g:avim_termguicolors = v:false
    call avim#colors#SetupTrueColor()
    call assert_false(&termguicolors)

    " "set notermguicolors" above is a choice of the user, "auto" keeps it
    let g:avim_termguicolors = 'auto'
    call avim#colors#SetupTrueColor()
    call assert_false(&termguicolors)
    unlet g:avim_termguicolors
    call avim#colors#SetupTrueColor()
    call assert_false(&termguicolors)

    let g:avim_termguicolors = 'on'
    call avim#colors#SetupTrueColor()
    call assert_true(&termguicolors)
    " it is not turned off, also not by "off"
    let g:avim_termguicolors = 'off'
    call avim#colors#SetupTrueColor()
    call assert_true(&termguicolors)
  finally
    set notermguicolors
    unlet! g:avim_termguicolors
    call s:RestoreEnv(saved)
  endtry
endfunc

" Start aVim in a terminal with the environment "env", and return the value
" of 'termguicolors' and the name of the color scheme.
func s:StartedColors(env, vimargs = '')
  let unset = join(map(filter(copy(s:env_names), {_, n -> n != 'TERM'}),
        \ {_, n -> '-u ' .. n}))
  let buf = RunVimInTerminal('', #{rows: 24, cols: 100, wait_for_ruler: 0,
        \ cmd: 'env ' .. unset .. ' ' .. a:env .. ' ' .. GetVimProg()
        \ .. ' -u NORC -N -U NONE -i NONE --cmd "set t_u7=" ' .. a:vimargs})
  call WaitForAssert({-> assert_match('aVim', term_getline(buf, 1))})
  call delete('Xcolors')
  " The cursor is in a terminal that has a shell, leave it to type a command.
  call term_sendkeys(buf, "\<C-\>\<C-N>:call writefile([string(&termguicolors), g:colors_name, hlget('Normal')[0].guibg], 'Xcolors')\<CR>")
  call WaitForAssert({-> assert_true(filereadable('Xcolors') && len(readfile('Xcolors')) == 3)})
  let result = readfile('Xcolors')
  call delete('Xcolors')
  call term_sendkeys(buf, ":qall!\<CR>")
  call WaitForAssert({-> assert_equal('finished', term_getstatus(buf))})
  exe buf .. 'bwipe!'
  return result
endfunc

" At startup the RGB colors are used in a terminal that can draw them, the
" fixed colors of the 256 color palette otherwise, and the color scheme is
" the one of aVim unless the vimrc chose one.
func Test_avim_colors_at_startup()
  CheckRunVimInTerminal
  CheckUnix
  CheckNotGui
  CheckFeature termguicolors
  CheckExecutable env

  call assert_equal(['1', 'avim', '#16181d'], s:StartedColors('COLORTERM=truecolor TERM=xterm-256color'))
  call assert_equal(['1', 'avim', '#16181d'], s:StartedColors('TERM_PROGRAM=ghostty TERM=xterm-256color'))
  call assert_equal(['0', 'avim', '#16181d'], s:StartedColors('TERM=xterm-256color'))
  call assert_equal(['0', 'avim', '#16181d'], s:StartedColors('COLORTERM=truecolor TERM=linux'))
  " not when the user chose
  call assert_equal(['0', 'avim', '#16181d'], s:StartedColors('COLORTERM=truecolor TERM=xterm-256color',
        \ '--cmd "let g:avim_termguicolors = \"off\""'))
  call assert_equal(['1', 'avim', '#16181d'], s:StartedColors('TERM=xterm-256color',
        \ '--cmd "let g:avim_termguicolors = \"on\""'))
  call assert_equal(['0', 'avim', '#16181d'], s:StartedColors('COLORTERM=truecolor TERM=xterm-256color',
        \ '--cmd "set notermguicolors"'))
  " the color scheme of the vimrc is kept
  call assert_equal(['1', 'desert', '#333333'], s:StartedColors('COLORTERM=truecolor TERM=xterm-256color',
        \ '--cmd "colorscheme desert"'))
endfunc

" ":lo" stays ":loadview" because that is listed before "lookup".
func Test_avim_lookup_name()
  call assert_equal('loadview', fullcommand('lo'))
  call assert_equal('lockmarks', fullcommand('loc'))
  call assert_equal('lolder', fullcommand('lol'))
  call assert_equal('lopen', fullcommand('lop'))
  call assert_equal('lookup', fullcommand('loo'))
  call assert_equal('lookup', fullcommand('look'))
  call assert_equal('lookup', fullcommand('lookup'))
endfunc

" ":se" stays ":set" because "set" is listed before "search".
func Test_avim_search_name()
  call assert_equal('set', fullcommand('se'))
  call assert_equal('set', fullcommand('set'))
  call assert_equal('search', fullcommand('sea'))
  call assert_equal('search', fullcommand('sear'))
  call assert_equal('search', fullcommand('search'))
  call assert_equal('setfiletype', fullcommand('setf'))
  call assert_equal('setglobal', fullcommand('setg'))
  call assert_equal('setlocal', fullcommand('setl'))
  call assert_equal('sfind', fullcommand('sf'))
endfunc

func s:SLines()
  return map(getbufline(winbufnr(avim#search#Popup()), 1, '$'), {_, l -> trim(l, " \t", 2)})
endfunc

func s:STypes(lnum)
  return map(prop_list(a:lnum, {'bufnr': winbufnr(avim#search#Popup())}), {_, p -> p.type})
endfunc

" Wait until the scan has finished and the dialog text matches "pat".
func s:WaitSearch(pat)
  call WaitFor({-> avim#search#IsOpen()
        \ && join(s:SLines(), "\n") =~# a:pat
        \ && join(s:SLines(), "\n") !~# 'searching'})
endfunc

" A directory of files for the Look Up dialog.  ".git" and a symlink directory
" hold text that must not be found.  "skip.bin" holds a NUL.
func s:SearchTree()
  let dir = tempname()
  let outside = tempname()
  call mkdir(dir .. '/sub', 'p')
  call mkdir(dir .. '/.git', 'p')
  call mkdir(outside, 'p')
  call writefile(['one target line', 'TWO', 'target again'], dir .. '/a.txt')
  call writefile(['nothing here'], dir .. '/sub/b.txt')
  call writefile(['target-secret-git'], dir .. '/.git/config')
  call writefile(['link-secret-text'], outside .. '/hidden.txt')
  " A NL in binary mode is written as a NUL.
  call writefile(["UNIQUEBIN\nMORE"], dir .. '/skip.bin', 'b')
  call system('ln -s ' .. shellescape(outside) .. ' ' .. shellescape(dir .. '/linkdir'))
  exe 'cd ' .. fnameescape(dir)
  return dir
endfunc

" The Look Up dialog: what a finding looks like, Tab and the arrows, and Enter
" and Space opening the file at the matched line.
func Test_avim_search_dialog()
  call s:SkipSmallScreen()
  call s:SearchTree()
  call avim#Setup()
  call win_gotoid(s:Panels().diff)
  let main = s:Panels().main
  let mainbuf = winbufnr(main)
  call assert_match('search#Open', maparg('<Space>l', 'n'))

  call avim#search#Open()
  call assert_true(avim#search#IsOpen())
  call assert_equal('Look up string', s:SLines()[0])
  call assert_equal('Query', s:SLines()[2])
  call assert_equal('', s:SLines()[3])
  call assert_equal('Findings', s:SLines()[5])
  call assert_equal('Type to look up text in files', s:SLines()[6])
  call assert_match('AvimDlgLabelFocus', join(s:STypes(3), ' '))
  let pos = popup_getpos(avim#search#Popup())
  call assert_equal((&columns - pos.width) / 2 + 1, pos.col)
  call assert_equal((&lines - pos.height) / 2 + 1, pos.line)
  let shadow = popup_getpos(avim#search#Shadow())
  call assert_equal([pos.line + 1, pos.col + 2, pos.width, pos.height],
        \ [shadow.line, shadow.col, shadow.width, shadow.height])
  call assert_true(popup_getoptions(avim#search#Shadow()).zindex
        \ < popup_getoptions(avim#search#Popup()).zindex)

  " Esc closes and does not open a file.  Space in the query is text.
  let curwin = win_getid()
  call feedkeys('tar ', 'xt')
  call assert_true(avim#search#IsOpen())
  call assert_equal(curwin, win_getid())
  call assert_match('^tar ', getbufline(winbufnr(avim#search#Popup()), 4)[0])
  call feedkeys("\<Esc>", 'xt')
  call assert_false(avim#search#IsOpen())
  call assert_equal(mainbuf, winbufnr(main))

  " The last query is restored, then replaced by what is typed.
  call avim#search#Open()
  call assert_match('^tar ', getbufline(winbufnr(avim#search#Popup()), 4)[0])
  call feedkeys("\<C-U>target", 'xt')
  call s:WaitSearch('a\.txt:1  one target line')
  let lines = s:SLines()
  call assert_equal('target', lines[3])
  call assert_equal('Findings  (2)', lines[5])
  let first = index(lines, 'a.txt:1  one target line') + 1
  let second = index(lines, 'a.txt:3  target again') + 1
  call assert_true(first > 1)
  call assert_equal(first + 1, second)
  " the line number and the matched text are marked, and the row is dim
  " while the query still has the focus
  call assert_match('AvimDlgBox', join(s:STypes(first), ' '))
  call assert_match('AvimDlgMatch', join(s:STypes(first), ' '))
  call assert_match('AvimDlgSelNC', join(s:STypes(first), ' '))
  call assert_notmatch('AvimDlgSel\>', join(s:STypes(first), ' '))

  " Tab, then Down, lands on the second finding.  Enter opens that line.
  call feedkeys("\<Tab>\<Down>", 'xt')
  call assert_equal(curwin, win_getid())
  call assert_match('AvimDlgLabelFocus', join(s:STypes(6), ' '))
  call assert_match('AvimDlgSel\>', join(s:STypes(second), ' '))
  call assert_notmatch('AvimDlgSel\>', join(s:STypes(first), ' '))
  call feedkeys("\<CR>", 'xt')
  call assert_false(avim#search#IsOpen())
  call assert_equal(main, win_getid())
  call assert_equal('a.txt', fnamemodify(bufname(winbufnr(main)), ':t'))
  call assert_equal(3, line('.', main))
  call assert_equal(1, col('.', main))

  " Space on the first finding opens the first match.
  call avim#search#Open()
  call feedkeys("\<C-U>target", 'xt')
  call s:WaitSearch('a\.txt:1  one target line')
  call feedkeys("\<Tab> ", 'xt')
  call assert_false(avim#search#IsOpen())
  call assert_equal(1, line('.', main))
  call assert_equal(5, col('.', main))

  " An open buffer is searched as it is now, not as it is on disk.
  call append(3, 'ONLYINBUFFER')
  call avim#search#Open()
  call feedkeys("\<C-U>ONLYINBUFFER", 'xt')
  call s:WaitSearch('a\.txt:4  ONLYINBUFFER')
  call feedkeys("\<Esc>", 'xt')

  " Lower case ignores case.  An upper case character does not.
  call avim#search#Open()
  call feedkeys("\<C-U>two", 'xt')
  call s:WaitSearch('a\.txt:2  TWO')
  call assert_equal('Findings  (1)', s:SLines()[5])
  call feedkeys("\<Esc>", 'xt')
  call avim#search#Open()
  call feedkeys("\<C-U>Target", 'xt')
  call s:WaitSearch('Findings  (0)')
  call assert_equal('No matches', s:SLines()[6])
  call feedkeys("\<Esc>", 'xt')

  " ".git", a binary file and a symlink directory are not searched.
  for hidden in ['target-secret-git', 'UNIQUEBIN', 'link-secret-text']
    call avim#search#Open()
    call feedkeys("\<C-U>" .. hidden, 'xt')
    call s:WaitSearch('Findings  (0)')
    call assert_equal('No matches', s:SLines()[6])
    call feedkeys("\<Esc>", 'xt')
  endfor

  " :lookup takes the rest of the line, including a space.  :search is its old
  " name.
  for cmd in ['lookup', 'search']
    execute cmd 'some text | ' .. cmd
    call assert_true(avim#search#IsOpen())
    call assert_equal('some text | ' .. cmd, s:SLines()[3])
    call feedkeys("\<Esc>", 'xt')
  endfor

  call feedkeys("\<Space>l", 'xt')
  call assert_true(avim#search#IsOpen())
  call feedkeys("\<Esc>", 'xt')
  call assert_false(avim#search#IsOpen())
endfunc

" ":f" stays ":file" and ":fin" stays ":find" because those are listed before
" "fsearch".  ":fs" is ":fsearch".
func Test_avim_fsearch_name()
  call assert_equal('file', fullcommand('f'))
  call assert_equal('file', fullcommand('fi'))
  call assert_equal('file', fullcommand('file'))
  call assert_equal('find', fullcommand('fin'))
  call assert_equal('find', fullcommand('find'))
  call assert_equal('fold', fullcommand('fo'))
  call assert_equal('fold', fullcommand('fold'))
  call assert_equal('for', fullcommand('for'))
  call assert_equal('function', fullcommand('fu'))
  call assert_equal('function', fullcommand('function'))
  call assert_equal('fsearch', fullcommand('fs'))
  call assert_equal('fsearch', fullcommand('fse'))
  call assert_equal('fsearch', fullcommand('fsearch'))
endfunc

func s:FLines()
  return map(getbufline(winbufnr(avim#fsearch#Popup()), 1, '$'), {_, l -> trim(l, " \t", 2)})
endfunc

func s:FTypes(lnum)
  return map(prop_list(a:lnum, {'bufnr': winbufnr(avim#fsearch#Popup())}), {_, p -> p.type})
endfunc

" Wait until the scan has finished and the dialog text matches "pat".
func s:WaitFiles(pat)
  call WaitFor({-> avim#fsearch#IsOpen()
        \ && join(s:FLines(), "\n") =~# a:pat
        \ && join(s:FLines(), "\n") !~# 'searching'})
endfunc

" A directory of files for the File Search dialog.  ".git" and a symlink
" directory hold names that must not be found.  "plain.txt" holds text that
" must not be found.  "skip.bin" is binary and is found by its name.
func s:FileTree()
  let dir = tempname()
  let outside = tempname()
  call mkdir(dir .. '/sub', 'p')
  call mkdir(dir .. '/.git', 'p')
  call mkdir(outside, 'p')
  call writefile(['nope'], dir .. '/sub/bar.c')
  call writefile(['nope'], dir .. '/bar-two.txt')
  call writefile(['ONLYINTEXT'], dir .. '/plain.txt')
  call writefile(['Case'], dir .. '/CaseName.txt')
  call writefile(['secret-git'], dir .. '/.git/secret-git')
  call writefile(['link-secret'], outside .. '/link-secret.txt')
  " A NL in binary mode is written as a NUL.
  call writefile(["UNIQUEBIN\nMORE"], dir .. '/skip.bin', 'b')
  call system('ln -s ' .. shellescape(outside) .. ' ' .. shellescape(dir .. '/linkdir'))
  exe 'cd ' .. fnameescape(dir)
  return dir
endfunc

" The File Search dialog: a path is a hit, text inside a file is not, and
" Enter and Space open that file.
func Test_avim_fsearch_dialog()
  call s:SkipSmallScreen()
  call s:FileTree()
  call avim#Setup()
  call win_gotoid(s:Panels().diff)
  let main = s:Panels().main
  let mainbuf = winbufnr(main)
  call assert_match('fsearch#Open', maparg('<Space>o', 'n'))

  call avim#fsearch#Open()
  call assert_true(avim#fsearch#IsOpen())
  call assert_equal('Open file', s:FLines()[0])
  call assert_equal('Query', s:FLines()[2])
  call assert_equal('', s:FLines()[3])
  call assert_equal('Files', s:FLines()[5])
  call assert_equal('Type to search for a file name', s:FLines()[6])
  call assert_match('AvimDlgLabelFocus', join(s:FTypes(3), ' '))
  let pos = popup_getpos(avim#fsearch#Popup())
  call assert_equal((&columns - pos.width) / 2 + 1, pos.col)
  call assert_equal((&lines - pos.height) / 2 + 1, pos.line)
  let shadow = popup_getpos(avim#fsearch#Shadow())
  call assert_equal([pos.line + 1, pos.col + 2, pos.width, pos.height],
        \ [shadow.line, shadow.col, shadow.width, shadow.height])
  call assert_true(popup_getoptions(avim#fsearch#Shadow()).zindex
        \ < popup_getoptions(avim#fsearch#Popup()).zindex)

  " Esc closes and does not open a file.  Space in the query is text.
  let curwin = win_getid()
  call feedkeys('ba ', 'xt')
  call assert_true(avim#fsearch#IsOpen())
  call assert_equal(curwin, win_getid())
  call assert_match('^ba ', getbufline(winbufnr(avim#fsearch#Popup()), 4)[0])
  call feedkeys("\<Esc>", 'xt')
  call assert_false(avim#fsearch#IsOpen())
  call assert_equal(mainbuf, winbufnr(main))

  " The last query is restored, then replaced by what is typed.
  call avim#fsearch#Open()
  call assert_match('^ba ', getbufline(winbufnr(avim#fsearch#Popup()), 4)[0])
  call feedkeys("\<C-U>bar", 'xt')
  call s:WaitFiles('bar-two\.txt')
  let lines = s:FLines()
  call assert_equal('bar', lines[3])
  call assert_equal('Files  (2)', lines[5])
  let first = index(lines, 'bar-two.txt') + 1
  let second = index(lines, 'sub/bar.c') + 1
  call assert_true(first > 1)
  call assert_equal(first + 1, second)
  " the matched text is marked, and the row is dim while the query has focus
  call assert_match('AvimDlgMatch', join(s:FTypes(first), ' '))
  call assert_match('AvimDlgSelNC', join(s:FTypes(first), ' '))
  call assert_notmatch('AvimDlgSel\>', join(s:FTypes(first), ' '))

  " Tab, then Down, lands on the second file.  Enter opens it at the top.
  call feedkeys("\<Tab>\<Down>", 'xt')
  call assert_equal(curwin, win_getid())
  call assert_match('AvimDlgLabelFocus', join(s:FTypes(6), ' '))
  call assert_match('AvimDlgSel\>', join(s:FTypes(second), ' '))
  call assert_notmatch('AvimDlgSel\>', join(s:FTypes(first), ' '))
  call feedkeys("\<CR>", 'xt')
  call assert_false(avim#fsearch#IsOpen())
  call assert_equal(main, win_getid())
  call assert_equal('bar.c', fnamemodify(bufname(winbufnr(main)), ':t'))
  call assert_equal(1, line('.', main))

  " Space on the first file opens that file.
  call avim#fsearch#Open()
  call feedkeys("\<C-U>bar", 'xt')
  call s:WaitFiles('bar-two\.txt')
  call feedkeys("\<Tab> ", 'xt')
  call assert_false(avim#fsearch#IsOpen())
  call assert_equal('bar-two.txt', fnamemodify(bufname(winbufnr(main)), ':t'))
  call assert_equal(1, line('.', main))

  " Text that exists only inside a file is not a file name.
  call avim#fsearch#Open()
  call feedkeys("\<C-U>ONLYINTEXT", 'xt')
  call s:WaitFiles('Files  (0)')
  call assert_equal('No matches', s:FLines()[6])
  call feedkeys("\<Esc>", 'xt')

  " A binary file is found by its name.
  call avim#fsearch#Open()
  call feedkeys("\<C-U>skip", 'xt')
  call s:WaitFiles('skip\.bin')
  call assert_equal('Files  (1)', s:FLines()[5])
  call feedkeys("\<Esc>", 'xt')

  " Lower case ignores case.  An upper case character does not.
  call avim#fsearch#Open()
  call feedkeys("\<C-U>casename", 'xt')
  call s:WaitFiles('CaseName\.txt')
  call assert_equal('Files  (1)', s:FLines()[5])
  call feedkeys("\<Esc>", 'xt')
  call avim#fsearch#Open()
  call feedkeys("\<C-U>casE", 'xt')
  call s:WaitFiles('Files  (0)')
  call assert_equal('No matches', s:FLines()[6])
  call feedkeys("\<Esc>", 'xt')

  " ".git" and a symlink directory are not searched.
  for hidden in ['secret-git', 'link-secret']
    call avim#fsearch#Open()
    call feedkeys("\<C-U>" .. hidden, 'xt')
    call s:WaitFiles('Files  (0)')
    call assert_equal('No matches', s:FLines()[6])
    call feedkeys("\<Esc>", 'xt')
  endfor

  " :fsearch takes the rest of the line, including a space.
  execute 'fsearch some name'
  call assert_true(avim#fsearch#IsOpen())
  call assert_equal('some name', s:FLines()[3])
  call feedkeys("\<Esc>", 'xt')

  call feedkeys("\<Space>o", 'xt')
  call assert_true(avim#fsearch#IsOpen())
  call feedkeys("\<Esc>", 'xt')
  call assert_false(avim#fsearch#IsOpen())
endfunc

" A redraw or an autocmd in the middle of :export used to be parsed as part
" of that export.  Startup hits this while reading avim.vim: the screen
" updates, and E1043 ("Invalid command after :export") stops VimEnter.
func Test_avim_export_survives_redraw()
  let save_port = getenv('AVIM_COMP_PORT')
  call setenv('AVIM_COMP_PORT', '9')
  let lines =<< trim END
    vim9script
    def Trigger(): number
      redraw
      doautocmd User AvimExportProbe
      return 1
    enddef
    g:avim_export_probe = 0
    autocmd! User AvimExportProbe
    autocmd User AvimExportProbe g:avim_export_probe = 1
    export var probed = Trigger()
    autocmd! User AvimExportProbe
    assert_equal(1, probed)
    assert_equal(1, g:avim_export_probe)
  END
  call writefile(lines, 'Xexport.vim', 'D')
  try
    source Xexport.vim
  finally
    autocmd! User AvimExportProbe
    unlet! g:avim_export_probe
    if save_port is v:null || save_port == ''
      call setenv('AVIM_COMP_PORT', v:null)
    else
      call setenv('AVIM_COMP_PORT', save_port)
    endif
  endtry
endfunc

" <Space>r in the File Explorer renames the file where its name is.
func Test_avim_rename_file()
  let save = getcwd()
  let dir = tempname()
  call mkdir(dir .. '/sub', 'p')
  call writefile(['one'], dir .. '/sub/a.txt')
  call writefile(['two'], dir .. '/sub/b.txt')
  let g:avim_harness = &shell
  exe 'cd ' .. fnameescape(dir)
  try
    call avim#Setup()
    call avim#OpenFile(dir .. '/sub/a.txt')
    let nr = bufnr(dir .. '/sub/a.txt')
    call avim#GotoView('files')
    call search('sub')
    call feedkeys("\<CR>", 'xt')
    call search(' a\.txt')

    " <Esc> leaves the name, a taken or a bad name is refused
    call feedkeys(" rzz\<Esc>", 'xt')
    call assert_false(avim#rename#IsOpen())
    call assert_true(filereadable('sub/a.txt'))
    call feedkeys(" r\<C-E>\<C-U>b.txt\<CR>", 'xt')
    call assert_true(avim#rename#IsOpen())
    call assert_match('b.txt already exists', execute('messages'))
    call feedkeys("\<C-E>\<C-U>../c\<CR>", 'xt')
    call assert_match('path separator', execute('messages'))
    call feedkeys("\<Esc>", 'xt')
    call assert_equal(['two'], readfile('sub/b.txt'))

    " the input lies over the name, with the cursor before the extension
    call feedkeys(" R", 'xt')
    let pos = popup_getpos(avim#rename#Popup())
    let at = screenpos(win_getid(), line('.'), stridx(getline('.'), 'a.txt') + 1)
    call assert_equal([at.row, at.col], [pos.line, pos.col])
    call feedkeys("2\<CR>", 'xt')
    call assert_false(avim#rename#IsOpen())
    call assert_false(filereadable('sub/a.txt'))
    call assert_equal(['one'], readfile('sub/a2.txt'))
    call WaitForAssert({-> assert_match('a2\.txt', getline('.'))})

    " the tab follows the file, and can be written
    call assert_equal(dir .. '/sub/a2.txt', fnamemodify(bufname(nr), ':p'))
    call assert_equal(['Agent', 'a2.txt'], avim#TabLabels())
    call setbufline(nr, 1, 'changed')

    " a file with changes is not renamed
    call feedkeys(" r", 'xt')
    call assert_false(avim#rename#IsOpen())
    call avim#Goto('main')
    write
    call assert_equal(['changed'], readfile(dir .. '/sub/a2.txt'))

    " a file of which the tab was closed does not come back as a tab
    call avim#CloseTab()
    call assert_equal(['Agent'], avim#TabLabels())
    call avim#GotoView('files')
    call feedkeys(" r3\<CR>", 'xt')
    call assert_true(filereadable('sub/a23.txt'))
    call assert_equal(['Agent'], avim#TabLabels())

    " a file in a tab that is not shown: Vim does not say that it is gone, and
    " does not wait a second for that to be read
    call avim#OpenFile(dir .. '/sub/a23.txt')
    call avim#OpenFile(dir .. '/sub/b.txt')
    call avim#GotoView('files')
    call search(' a23\.txt')
    messages clear
    let start = reltime()
    call feedkeys(" r4\<CR>", 'xt')
    call assert_true(reltimefloat(reltime(start)) < 0.9)
    call assert_notmatch('E211', execute('messages'))
    call assert_equal(['Agent', 'a234.txt', 'b.txt'], avim#TabLabels())
    call assert_equal(bufnr('b.txt$'), winbufnr(s:Panels().main))

    " the Diff Explorer renames nothing
    call avim#GotoView('diff')
    call feedkeys(" r", 'xt')
    call assert_false(avim#rename#IsOpen())
  finally
    call avim#rename#Close()
    call avim#Release()
    unlet g:avim_harness
    silent! only!
    silent! %bwipe!
    exe 'cd ' .. fnameescape(save)
    call delete(dir, 'rf')
  endtry
endfunc

" <Space>r in the File Explorer renames a directory, with all that knows about
" the files in it.
func Test_avim_rename_directory()
  let save = getcwd()
  let dir = resolve(tempname())
  call mkdir(dir .. '/top/sub.d/[id]', 'p')
  call mkdir(dir .. '/top/sub.d2')
  call mkdir(dir .. '/top/taken')
  call writefile(['one', 'two'], dir .. '/top/sub.d/a.txt')
  call writefile(['deep'], dir .. '/top/sub.d/[id]/b.txt')
  call writefile(['gone'], dir .. '/top/sub.d/gone.txt')
  call writefile(['closed'], dir .. '/top/sub.d/closed.txt')
  call writefile(['next'], dir .. '/top/sub.d2/c.txt')
  let g:avim_harness = &shell
  exe 'cd ' .. fnameescape(dir)
  let save_dir = &directory
  set directory=. swapfile
  try
    call avim#Setup()
    call avim#OpenFile(dir .. '/top/sub.d/closed.txt')
    call avim#CloseTab()
    for name in ['sub.d/a.txt', 'sub.d/[id]/b.txt', 'sub.d2/c.txt', 'sub.d/gone.txt']
      call avim#OpenFile(dir .. '/top/' .. name)
    endfor
    let labels = avim#TabLabels()
    call assert_equal(['Agent', 'a.txt', 'b.txt', 'c.txt', 'gone.txt'], labels)
    let [a, b, c, gone] = map(['a.txt', 'b.txt', 'c.txt', 'gone.txt'],
          \ {_, n -> bufnr(n .. '$')})
    call delete('top/sub.d/gone.txt')
    call assert_true(filereadable('top/sub.d/.a.txt.swp'))

    " a comment on a line of a file in it
    call avim#OpenFile(dir .. '/top/sub.d/a.txt')
    call cursor(2, 1)
    call feedkeys(" rwhy two\<Tab>\<CR>", 'xt')
    call assert_equal(1, avim#comment#Total())

    call avim#GotoView('files')
    call search('top')
    call feedkeys("l", 'xt')
    call search('sub\.d ')
    call feedkeys("l", 'xt')
    call search('\[id\]')
    call feedkeys("l", 'xt')
    call assert_equal(1, search('b\.txt', 'nw') > 0)
    call search('sub\.d ')

    " <Esc> leaves the name, a taken or a bad name is refused
    call feedkeys(" rzz\<Esc>", 'xt')
    call assert_false(avim#rename#IsOpen())
    call assert_true(isdirectory('top/sub.d'))
    call feedkeys(" r\<C-U>taken\<CR>", 'xt')
    call assert_true(avim#rename#IsOpen())
    call assert_match('taken already exists', execute('1messages'))
    call feedkeys("\<C-U>x/y\<CR>", 'xt')
    call assert_match('path separator', execute('1messages'))
    call feedkeys("\<C-U>\<CR>", 'xt')
    call assert_match('type a directory name', execute('1messages'))
    call feedkeys("\<Esc>", 'xt')

    " not with changes in a file in it, these would be lost
    call setbufline(b, 1, 'changed')
    call feedkeys(" r", 'xt')
    call assert_false(avim#rename#IsOpen())
    call assert_match('write the changes in top/sub.d/\[id\]/b.txt before renaming top/sub.d',
          \ execute('1messages'))
    call setbufline(b, 1, 'deep')
    call setbufvar(b, '&modified', 0)

    " the input lies over the name, with the cursor at the end of it
    call feedkeys(" r", 'xt')
    let pos = popup_getpos(avim#rename#Popup())
    let at = screenpos(win_getid(), line('.'), stridx(getline('.'), 'sub.d') + 1)
    call assert_equal([at.row, at.col], [pos.line, pos.col])
    messages clear
    let start = reltime()
    call feedkeys("-new\<CR>", 'xt')
    call assert_true(reltimefloat(reltime(start)) < 0.9)
    call assert_notmatch('E211', execute('messages'))
    call assert_equal(a, winbufnr(s:Panels().main))
    call assert_false(avim#rename#IsOpen())
    call assert_false(isdirectory('top/sub.d'))
    call assert_equal(['one', 'two'], readfile('top/sub.d-new/a.txt'))

    " the cursor is on it, and what was open in it still is
    call WaitForAssert({-> assert_match('sub\.d-new', getline('.'))})
    call assert_match('\[id\]', getline(line('.') + 1))
    call assert_match('b\.txt', getline(line('.') + 2))

    " the tabs follow, only those of files in it and none for a closed file
    call assert_equal(labels, avim#TabLabels())
    call assert_equal(['a.txt', '[id]/b.txt', 'gone.txt'],
          \ map([a, b, gone], {_, n -> strpart(getbufinfo(n)[0].name,
          \ len(dir .. '/top/sub.d-new/'))}))
    call assert_equal(dir .. '/top/sub.d2/c.txt', getbufinfo(c)[0].name)
    call assert_equal([], filter(getbufinfo(),
          \ {_, i -> stridx(i.name, dir .. '/top/sub.d/') == 0}))
    " the only copy of a file that is gone stays
    call assert_equal(['gone'], getbufline(gone, 1, '$'))

    " each has one swap file, with the new name
    call assert_equal(1, getbufvar(a, '&swapfile'))
    call assert_equal(['.a.txt.swp', '.gone.txt.swp'],
          \ sort(readdir('top/sub.d-new', {n -> n =~ '\.sw.$'})))
    call assert_equal(['.b.txt.swp'],
          \ readdir('top/sub.d-new/[id]', {n -> n =~ '\.sw.$'}))

    " the comment too
    call assert_equal(1, avim#comment#Total())
    call assert_match('top/sub\.d-new/a\.txt:2\n', avim#comment#Prompt(dir))

    " and they can be written
    call setbufline(b, 1, 'changed')
    call win_execute(s:Panels().main, 'buffer ' .. b .. ' | write')
    call assert_equal(['changed'], readfile('top/sub.d-new/[id]/b.txt'))
    call assert_false(isdirectory('top/sub.d'))

    " a link is renamed, not what it links to
    call writefile(['by link'], 'top/sub.d-new/d.txt')
    call system('ln -s top/sub.d-new link')
    call avim#OpenFile(dir .. '/link/d.txt')
    let d = bufnr()
    call avim#GotoView('files')
    call avim#RedrawFiles()
    call assert_true(search('link') > 0)
    call feedkeys(" r2\<CR>", 'xt')
    call assert_equal('link', getftype('link2'))
    call assert_equal('', getftype('link'))
    call assert_equal(dir .. '/top/sub.d-new/a.txt', getbufinfo(a)[0].name)
    call setbufline(d, 1, 'changed')
    call win_execute(s:Panels().main, 'buffer ' .. d .. ' | write')
    call assert_equal(['changed'], readfile('top/sub.d-new/d.txt'))
    call assert_equal('', getftype('link'))
    call assert_equal(dir .. '/link2/d.txt', fnamemodify(bufname(d), ':p'))
  finally
    call avim#rename#Close()
    call avim#Release()
    unlet g:avim_harness
    let &directory = save_dir
    set swapfile&
    silent! only!
    silent! %bwipe!
    exe 'cd ' .. fnameescape(save)
    call delete(dir, 'rf')
  endtry
endfunc

" When a directory cannot be renamed nothing changes.
func Test_avim_rename_directory_fails()
  CheckNotRoot
  let save = getcwd()
  let dir = resolve(tempname())
  call mkdir(dir .. '/top/sub', 'p')
  call writefile(['one'], dir .. '/top/sub/a.txt')
  let g:avim_harness = &shell
  exe 'cd ' .. fnameescape(dir)
  try
    call avim#Setup()
    call avim#OpenFile(dir .. '/top/sub/a.txt')
    let nr = bufnr()
    let swap = &l:swapfile
    call avim#GotoView('files')
    call search('top')
    call feedkeys("l", 'xt')
    call search('sub')
    call setfperm('top', 'r-xr-xr-x')
    call feedkeys(" r2\<CR>", 'xt')
    call assert_true(avim#rename#IsOpen())
    call assert_match('cannot rename sub', execute('1messages'))
    call feedkeys("\<Esc>", 'xt')
    call assert_equal(['sub'], readdir('top'))
    call assert_equal(dir .. '/top/sub/a.txt', getbufinfo(nr)[0].name)
    call assert_equal(swap, getbufvar(nr, '&swapfile'))
  finally
    call setfperm(dir .. '/top', 'rwxr-xr-x')
    call avim#rename#Close()
    call avim#Release()
    unlet g:avim_harness
    silent! only!
    silent! %bwipe!
    exe 'cd ' .. fnameescape(save)
    call delete(dir, 'rf')
  endtry
endfunc

func Test_avim_settings_command()
  call assert_equal('settings', fullcommand('settings'))
  call assert_equal('settings', fullcommand('sett'))
  call assert_equal('set', fullcommand('se'))
  call assert_equal('set', fullcommand('set'))
  call assert_equal('setlocal', fullcommand('setl'))
  call assert_equal('search', fullcommand('sea'))
endfunc

" The line of ~/.avimrc that is changed for a setting.
func Test_avim_settings_set_line()
  let Set = function('avim#settings#SetLine')
  let new = ['" Changed with :settings', "let g:avim_explorer = 'files'"]

  " only the value changes, a comment and the line breaks stay
  call assert_equal(['a', "let g:avim_explorer = 'files' \" mine", 'b', ''],
        \ Set(['a', 'let g:avim_explorer = "diff" " mine', 'b', ''], 'explorer', 'files'))
  call assert_equal(["let g:avim_explorer = 'files'\r", ''],
        \ Set(["let g:avim_explorer = get(g:, 'avim_explorer', 'diff')\r", ''], 'explorer', 'files'))
  " the last one counts
  call assert_equal(["let g:avim_explorer = 'x'", "let g:avim_explorer = 'files'", ''],
        \ Set(["let g:avim_explorer = 'x'", "let g:avim_explorer = 'y'", ''], 'explorer', 'files'))
  " a quote, and what is special for substitute()
  call assert_equal(["let g:avim_harness = 'a ''b'' & ~ \\1'", ''],
        \ Set(["let g:avim_harness = 'it''s'", ''], 'harness', "a 'b' & ~ \\1"))

  " no line, or one that must be left alone: added at the end
  call assert_equal(new + [''], Set([], 'explorer', 'files'))
  call assert_equal(['a'] + new + [''], Set(['a', ''], 'explorer', 'files'))
  call assert_equal(['a'] + new + [''], Set(['a'], 'explorer', 'files'))
  for line in ["  let g:avim_explorer = 'diff'", 'let g:avim_explorer = s:mine',
        \ "let g:avim_explorer = 'di' .. 'ff'", 'unlet g:avim_explorer']
    call assert_equal([line] + new + [''], Set([line, ''], 'explorer', 'files'), line)
  endfor
  let lines = ["let g:avim_explorer = 'di'", "\\ .. 'ff'"]
  call assert_equal(lines + new + [''], Set(lines + [''], 'explorer', 'files'))
  " another variable, a comment
  let lines = ["let g:avim_explorers = 'diff'", "\" let g:avim_explorer = 'diff'"]
  call assert_equal(lines + new + [''], Set(lines + [''], 'explorer', 'files'))
  " what is after :finish is not used
  call assert_equal(new + ['finish', 'a', ''], Set(['finish', 'a', ''], 'explorer', 'files'))
  call assert_equal(["a\r", new[0] .. "\r", new[1] .. "\r", ''], Set(["a\r", ''], 'explorer', 'files'))
  " Vim9 script has no :let
  call assert_equal(['vim9script', '# Changed with :settings', "g:avim_explorer = 'files'", ''],
        \ Set(['vim9script', ''], 'explorer', 'files'))
  call assert_equal(['vim9script', "g:avim_explorer = 'files' # c", ''],
        \ Set(['vim9script', "g:avim_explorer = 'diff' # c", ''], 'explorer', 'files'))
endfunc

func s:SettingsHome()
  let s:save_home = $HOME
  let s:save_viminit = getenv('VIMINIT')
  call setenv('VIMINIT', v:null)
  let $HOME = tempname()
  call mkdir($HOME, 'p')
  unlet! g:avim_harness
endfunc

func s:SettingsDone()
  call avim#settings#Close()
  call delete($HOME, 'rf')
  let $HOME = s:save_home
  call setenv('VIMINIT', s:save_viminit)
endfunc

" The check boxes in the dialog that are on.
func s:SettingsOn()
  return getbufline(winbufnr(avim#settings#Popup()), 1, '$')
        \ ->filter('v:val =~ "\\[x\\]"')
        \ ->map({_, l -> substitute(trim(l), '^\[x\] ', '', '')->substitute(' \+', ' ', 'g')})
endfunc

" The values in ~/.avimrc.
func s:SettingsStored()
  let result = []
  for line in readfile($HOME .. '/.avimrc')
    if line =~ '^let g:avim_'
      call add(result, substitute(line, '^let g:avim_', '', ''))
    endif
  endfor
  return result
endfunc

func Test_avim_settings_dialog()
  CheckFeature terminal
  call s:SettingsHome()
  try
    settings
    call assert_true(avim#settings#IsOpen())
    call assert_equal(['Diff Explorer', 'Visible'], s:SettingsOn())
    " opening it changes nothing
    call assert_equal('', glob($HOME .. '/.avimrc'))

    " Harness: none or one
    call feedkeys(' ', 'xt')
    call assert_equal(['Claude command to start', 'Diff Explorer', 'Visible'],
          \ [s:SettingsOn()[0] .. ' command to start'] + s:SettingsOn()[1:])
    call assert_equal("harness = 'claude'", s:SettingsStored()[0])
    call assert_equal('claude', g:avim_harness)
    call feedkeys('j ', 'xt')
    call assert_equal(['Copilot', 'Diff Explorer', 'Visible'], s:SettingsOn())
    call assert_equal("harness = 'copilot'", s:SettingsStored()[0])
    call feedkeys(' ', 'xt')
    call assert_equal(['Diff Explorer', 'Visible'], s:SettingsOn())
    call assert_equal("harness = ''", s:SettingsStored()[0])

    " Explorer and Terminal: always one
    call feedkeys("\<Tab> ", 'xt')
    call assert_equal(['Diff Explorer', 'Visible'], s:SettingsOn())
    call assert_match('always selected', getbufline(winbufnr(avim#settings#Popup()), 1, '$')[-2])
    call feedkeys('j ', 'xt')
    call assert_equal(['File Explorer', 'Visible'], s:SettingsOn())
    call feedkeys("\<Tab>j\<CR>\<CR>", 'xt')
    call assert_equal(['File Explorer', 'Hidden'], s:SettingsOn())
    call assert_equal(["harness = ''", "explorer = 'files'", "terminal = 'hidden'"], s:SettingsStored())
    call feedkeys('k ', 'xt')
    call assert_equal(['File Explorer', 'Visible'], s:SettingsOn())

    " the button, and the selection is there again
    call feedkeys("\<Tab>\<CR>", 'xt')
    call assert_false(avim#settings#IsOpen())
    settings
    call assert_equal(['File Explorer', 'Visible'], s:SettingsOn())
    call feedkeys("\<Esc>", 'xt')
    call assert_false(avim#settings#IsOpen())
    call assert_equal([], popup_list())

    " what another aVim stored is shown
    let lines = readfile($HOME .. '/.avimrc')
    call map(lines, {_, l -> substitute(l, "'files'", "'diff'", '')})
    call writefile(lines, $HOME .. '/.avimrc')
    settings
    call assert_equal(['Diff Explorer', 'Visible'], s:SettingsOn())
  finally
    call s:SettingsDone()
  endtry
endfunc

" The command of another harness is typed next to its check box.
func Test_avim_settings_other()
  CheckFeature terminal
  call s:SettingsHome()
  try
    let g:avim_harness = 'claude'
    settings
    call assert_equal('Claude', s:SettingsOn()[0])
    " nothing is stored without a command, and <CR> asks for one
    call feedkeys("jj \<CR>", 'xt')
    call assert_equal('Other', trim(s:SettingsOn()[0]))
    call assert_match('Type the command', getbufline(winbufnr(avim#settings#Popup()), 1, '$')[-2])
    call assert_equal('', glob($HOME .. '/.avimrc'))
    call feedkeys("\<Esc>", 'xt')
    call assert_true(avim#settings#IsOpen())
    call assert_equal('Claude', s:SettingsOn()[0])

    " j, k and Space are text there
    call feedkeys(" jk 'x'z\<BS>\<CR>", 'xt')
    call assert_equal("Other jk 'x'", s:SettingsOn()[0])
    call assert_equal("harness = 'jk ''x'''", s:SettingsStored()[0])
    call assert_equal("jk 'x'", g:avim_harness)

    " change it, <Tab> stores it
    call feedkeys("l\<Home>\<Del>a\<Tab>", 'xt')
    call assert_equal("harness = 'ak ''x'''", s:SettingsStored()[0])
    " an empty one is not stored
    call feedkeys("\<S-Tab>\<C-U>\<Down>", 'xt')
    call assert_equal("Other ak 'x'", s:SettingsOn()[0])
    call assert_equal("harness = 'ak ''x'''", s:SettingsStored()[0])
    " so does closing the dialog in another way
    call feedkeys("kli\<C-U>", 'xt')
    call popup_close(avim#settings#Popup())
    settings
    call assert_equal("Other ak 'x'", s:SettingsOn()[0])
    call feedkeys("l\<C-U>new", 'xt')
    call popup_close(avim#settings#Popup())
    call assert_equal("harness = 'new'", s:SettingsStored()[0])

    " another one unselects it, the command can be selected again
    settings
    call feedkeys('k ', 'xt')
    call assert_equal(['Copilot', 'Diff Explorer', 'Visible'], s:SettingsOn())
    call feedkeys("j \<Esc>", 'xt')
    call assert_equal('Other new', s:SettingsOn()[0])
    call feedkeys(' ', 'xt')
    call assert_equal(['Diff Explorer', 'Visible'], s:SettingsOn())
  finally
    call s:SettingsDone()
  endtry
endfunc

func Test_avim_settings_mouse()
  CheckFeature terminal
  call s:SettingsHome()
  let save_mouse = &mouse
  set mouse=a
  try
    settings
    let pos = popup_getpos(avim#settings#Popup())
    let lines = getbufline(winbufnr(avim#settings#Popup()), 1, '$')
    let Click = {text, col -> [test_setmouse(pos.core_line + match(lines, text), pos.core_col + col),
          \ feedkeys("\<LeftMouse>", 'xt')]}
    call Click('File Explorer', 5)
    call assert_equal(['File Explorer', 'Visible'], s:SettingsOn())
    call Click('File Explorer', 5)
    call assert_equal(['File Explorer', 'Visible'], s:SettingsOn())
    call Click('Hidden', 3)
    call assert_equal(['File Explorer', 'Hidden'], s:SettingsOn())
    call Click('Other', 20)
    call feedkeys('foo', 'xt')
    call Click('Defaults', 1)
    call assert_equal('Other foo', s:SettingsOn()[0])
    call Click('Close', 27)
    call assert_false(avim#settings#IsOpen())
    call assert_equal(["harness = 'foo'", "explorer = 'files'", "terminal = 'hidden'"], s:SettingsStored())
  finally
    let &mouse = save_mouse
    call s:SettingsDone()
  endtry
endfunc

" A file that cannot be written: the setting stays, and the dialog tells.
func Test_avim_settings_cannot_write()
  CheckFeature terminal
  CheckNotRoot
  call s:SettingsHome()
  try
    call setfperm($HOME, 'r-xr-xr-x')
    settings
    call feedkeys("\<Tab>j ", 'xt')
    call assert_equal(['Diff Explorer', 'Visible'], s:SettingsOn())
    call assert_match('Cannot write', getbufline(winbufnr(avim#settings#Popup()), 1, '$')[-2])
    call assert_false(exists('g:avim_explorer'))
    call setfperm($HOME, 'rwxr-xr-x')

    " a symlink and the permissions stay
    call writefile(['" mine'], $HOME .. '/real')
    call setfperm($HOME .. '/real', 'rw-------')
    call system(['ln', '-s', 'real', $HOME .. '/.avimrc'])
    call feedkeys(' ', 'xt')
    call assert_equal(['File Explorer', 'Visible'], s:SettingsOn())
    call assert_equal('link', getftype($HOME .. '/.avimrc'))
    call assert_equal('rw-------', getfperm($HOME .. '/real'))
    call assert_equal(['" mine', '" Changed with :settings', "let g:avim_explorer = 'files'"],
          \ readfile($HOME .. '/real'))
    call assert_equal([], glob($HOME .. '/*.tmp*', 0, 1))
  finally
    call setfperm($HOME, 'rwxr-xr-x')
    call s:SettingsDone()
  endtry
endfunc

" The settings are used when the panels are made.
func Test_avim_settings_startup()
  CheckFeature terminal
  call s:MakeRepo()
  call avim#Setup()
  let panels = s:Panels()
  call assert_equal('Diff Explorer', bufname(winbufnr(panels.diff)))
  let height = winheight(panels.term)
  let mode = mode(1)
  call avim#Release()
  silent! only!
  silent! %bwipe!

  let g:avim_explorer = 'files'
  let g:avim_terminal = 'hidden'
  call avim#Setup()
  let layout = winlayout()
  call assert_equal('File Explorer', bufname(winbufnr(layout[1][0][1])))
  call assert_match('sub', join(getbufline('File Explorer', 1, '$')))
  " only the tabs and the Main Panel, which has the cursor
  call assert_equal(2, len(layout[1][1][1]))
  call assert_equal(layout[1][1][1][1][1], win_getid())
  call assert_equal(mode, mode(1))
  call avim#ToggleTerminal()
  call assert_equal(height, winheight(s:Panels().term))
  call assert_equal('running', term_getstatus(winbufnr(s:Panels().term))[0 : 6])
  call avim#Release()
  silent! only!
  silent! %bwipe!

  " something else is the default
  let g:avim_explorer = 'foo'
  let g:avim_terminal = 3
  call avim#Setup()
  call assert_equal('Diff Explorer', bufname(winbufnr(s:Panels().diff)))
endfunc

" ~/.avimrc is made when aVim starts without one, the same as the installer
" makes, and it does not change how aVim starts.
func Test_avim_settings_create()
  CheckFeature terminal
  CheckExecutable bash
  call s:SettingsHome()
  let save_rt = $VIMRUNTIME
  let save_xdg = getenv('XDG_CONFIG_HOME')
  call setenv('XDG_CONFIG_HOME', v:null)
  let $VIMRUNTIME = fnamemodify($VIMRUNTIME, ':p')
  let avimrc = $HOME .. '/.avimrc'
  let scripts = fnamemodify('../../scripts/lib/common.sh', ':p')
  let Start = {args -> term_start([fnamemodify(GetVimProg(), ':p'), '-i', 'NONE', '--cmd', 'set t_u7='] + args,
        \ #{term_rows: 24, term_cols: 100, cwd: $HOME})}
  let Text = {buf -> join(map(range(1, 24), {_, l -> term_getline(buf, l)}), "\n")}
  try
    for vimrc in [[], ['let g:avim_terminal = "hidden"']]
      call delete(avimrc)
      if !empty(vimrc)
        call writefile(vimrc, $HOME .. '/.vimrc')
      endif
      " the second time ~/.avimrc is used
      let screens = []
      for i in [1, 2]
        let buf = Start([])
        call WaitForAssert({-> assert_match('Choose the agent harness', Text(buf))}, 10000)
        call WaitForAssert({-> assert_match('Standard Mode', Text(buf))}, 10000)
        call WaitForAssert({-> assert_equal(!empty(vimrc), Text(buf) !~ '\$')}, 10000)
        call assert_true(filereadable(avimrc))
        call term_sendkeys(buf, ":qa!\<CR>")
        call WaitForAssert({-> assert_equal('finished', term_getstatus(buf))}, 10000)
        exe buf .. 'bwipe!'
      endfor
      let made = readfile(avimrc, 'b')
      call delete(avimrc)
      let out = system(['bash', '-c', 'set -eu; . ' .. scripts .. '; setup_avimrc '
            \ .. $VIMRUNTIME .. '/avimrc_template.vim'])
      call assert_equal(0, v:shell_error, out)
      call assert_equal(readfile(avimrc, 'b'), made)
    endfor

    " not for another vimrc, and one that is there is not changed
    call delete(avimrc)
    let buf = Start(['-u', 'NORC', '-N'])
    call WaitForAssert({-> assert_match('Choose the agent harness', Text(buf))}, 10000)
    call term_sendkeys(buf, ":qa!\<CR>")
    call WaitForAssert({-> assert_equal('finished', term_getstatus(buf))}, 10000)
    exe buf .. 'bwipe!'
    call assert_equal('', glob(avimrc))
    call writefile(['" mine'], avimrc)
    call avim#settings#Create()
    call assert_equal(['" mine'], readfile(avimrc))
  finally
    let $VIMRUNTIME = save_rt
    call setenv('XDG_CONFIG_HOME', save_xdg)
    call s:SettingsDone()
  endtry
endfunc
