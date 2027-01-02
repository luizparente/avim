" Tests for ":startserver": the sessions of aVim on another device.

source util/check.vim
CheckFeature terminal
CheckUnix

func TearDown()
  silent! call avim#server#Reset()
endfunc

func s:Popup()
  return getbufline(winbufnr(avim#server#Popup()), 1, '$')
endfunc

func s:Feed(...)
  for line in a:000
    call avim#server#Feed(line)
  endfor
  " It is shown from a timer.
  sleep 20m
endfunc

func Test_avim_server_command()
  call assert_equal('startserver', fullcommand('startserver'))
  call assert_equal('startserver', fullcommand('starts'))
  " These were there first.
  for name in ['star', 'start', 'startinsert', 'starti']
    call assert_equal('startinsert', fullcommand(name))
  endfor
  call assert_equal('startreplace', fullcommand('startr'))
  call assert_equal('startgreplace', fullcommand('startg'))

  " Without a parent there is nothing to serve.
  call assert_match('starts from a terminal', execute('startserver'))
  call assert_equal(0, avim#server#Popup())
endfunc

func Test_avim_server_dialog()
  let save = [&lines, &columns]
  set lines=60 columns=120
  call s:Feed('progress 45 Encrypting')
  call assert_equal('progress', avim#server#State())
  let text = s:Popup()
  call assert_equal('Start the server', text[0])
  call assert_notequal(-1, index(text, 'Encrypting'))
  call assert_notequal(-1, index(text, '45%'))
  call assert_match('Cancel', text[-1])
  " The bar is as long as the progress.
  let bufnr = winbufnr(avim#server#Popup())
  let bar = index(text, '45%')
  let props = prop_list(bar, #{bufnr: bufnr})
  let width = props[0].length + props[1].length
  call assert_equal(width * 45 / 100, props[0].length)

  " All modules dark: a square with a border that is 4 modules wide.
  let url = 'http://192.168.1.2:2846/#ABCDEFGHIJKLMNOPQRSTUV'
  call s:Feed('url ' .. url, 'qr 21 ' .. repeat('f', 111), 'up 0')
  let text = s:Popup()
  let all = join(text, "\n")
  call assert_equal('Remote session', text[0])
  call assert_match('on another device now', all)
  call assert_match('Close remote session and continue locally', text[-1])
  call assert_match('\V' .. url, all)
  call assert_match('Scan it', all)
  call assert_equal(10, len(filter(copy(text), {_, v -> v =~ '^ *' .. repeat('█', 21) .. ' *$'})))
  call assert_equal(1, len(filter(copy(text), {_, v -> v =~ '^ *' .. repeat('▀', 21) .. ' *$'})))

  " Keys do not get through, and do not close it.
  new
  call setline(1, ['one', 'two'])
  call feedkeys("dd\<Esc>\<C-C>x", 'xt')
  call assert_equal(['one', 'two'], getline(1, '$'))
  call assert_notequal(0, avim#server#Popup())

  call s:Feed('up 1')
  call assert_match('1 device is connected', join(s:Popup(), "\n"))
  call s:Feed('up 2')
  call assert_match('2 devices are connected', join(s:Popup(), "\n"))

  " Without room for the code there is the address, and always the button.
  set lines=12
  call s:Feed('up 2')
  let text = s:Popup()
  call assert_inrange(5, 10, len(text))
  call assert_match('\V' .. url, join(text, "\n"))
  call assert_match('continue locally', text[-1])
  set lines=60

  call s:Feed('fail No way.')
  call assert_match('No way\.', join(s:Popup(), "\n"))
  call assert_match('Close', s:Popup()[-1])

  call s:Feed('off')
  call assert_equal('', avim#server#State())
  call assert_equal(0, avim#server#Popup())
  call assert_equal([], popup_list())
  call feedkeys('dd', 'xt')
  call assert_equal(['two'], getline(1, '$'))
  bwipe!
  let [&lines, &columns] = save
endfunc

" With an aVim in a terminal {{{1

func s:Repo()
  let dir = tempname()
  call mkdir(dir .. '/.claude/agents', 'p')
  call mkdir(dir .. '/.claude/skills/brew', 'p')
  call writefile(['one'], dir .. '/a.txt')
  call writefile(['---', 'name: pirate', 'description: Talks', '---'], dir .. '/.claude/agents/pirate.md')
  call writefile(['---', 'name: broken', 'description: Fails', '---'], dir .. '/.claude/agents/broken.md')
  call writefile(['---', 'name: brew', 'description: Coffee', '---'], dir .. '/.claude/skills/brew/SKILL.md')
  let git = 'git -C ' .. shellescape(dir)
  call system(git .. ' init -q')
  call system(git .. ' add -A')
  call system(git .. ' -c user.name=test -c user.email=test@example.com commit -q -m init')
  " The server looks at the name of the program.
  let script = fnamemodify('test_avim_server.py', ':p')
  call writefile(['#!/bin/sh', 'exec python3 ' .. shellescape(script) .. ' harness "$@"'],
        \ dir .. '-bin', '')
  call mkdir(dir .. '-home')
  call mkdir(dir .. '-path')
  call rename(dir .. '-bin', dir .. '-path/claude')
  call setfperm(dir .. '-path/claude', 'rwxr-xr-x')
  return dir
endfunc

func s:Start(repo)
  let $VIMRUNTIME = fnamemodify($VIMRUNTIME, ':p')
  return term_start([fnamemodify(GetVimProg(), ':p'), '-u', 'NORC', '-N', '-U', 'NONE', '-i', 'NONE',
        \ '--cmd', 'set t_u7=',
        \ '--cmd', 'let g:avim_harness = "claude"'], #{
        \ cwd: a:repo, term_rows: 50, term_cols: 120,
        \ env: #{HOME: a:repo .. '-home', CLAUDE_CONFIG_DIR: a:repo .. '-home/.claude',
        \     PATH: a:repo .. '-path:' .. $PATH},
        \ })
endfunc

func s:Screen(buf)
  return join(map(range(1, 50), {_, l -> term_getline(a:buf, l)}), "\n")
endfunc

func s:See(buf, pattern)
  call WaitForAssert({-> assert_match(a:pattern, s:Screen(a:buf))}, 15000)
endfunc

" Returns the address, '' when this computer is not in a network.
func s:Serve(buf)
  call term_sendkeys(a:buf, ":startserver\<CR>")
  call s:See(a:buf, 'continue locally\|not in a local network')
  return matchstr(s:Screen(a:buf), 'http://[0-9.]\+:\d\+/#[A-Za-z0-9_-]\{22}')
endfunc

func s:Client(url, steps)
  let name = tempname()
  call writefile(a:steps, name, 'D')
  let job = job_start(['python3', fnamemodify('test_avim_server.py', ':p'), 'client', a:url, name])
  call WaitFor({-> filereadable(name .. '.out')}, 60000)
  call assert_equal(['ok'], readfile(name .. '.out'))
  call delete(name .. '.out')
endfunc

func s:Stop(buf, repo)
  let parent = get(job_info(term_getjob(a:buf)), 'process', 0)
  if parent > 1
    call system('kill -TERM ' .. parent)
    call WaitFor({-> term_getstatus(a:buf) =~# 'finished'}, 5000)
    if term_getstatus(a:buf) !~# 'finished'
      call system('kill -KILL ' .. parent)
    endif
  endif
  if bufexists(a:buf)
    exe a:buf .. 'bwipe!'
  endif
  for part in ['', '-home', '-path', '.sessions']
    call delete(a:repo .. part, 'rf')
  endfor
endfunc

" The pids of the servers that "parent" started.
func s:Servers(parent)
  let pids = []
  for line in systemlist('ps -A -o pid= -o ppid= -o args=')
    let item = matchlist(line, '^\s*\(\d\+\)\s\+\(\d\+\)\s.*--avim-server')
    if !empty(item) && item[2] == a:parent
      call add(pids, item[1])
    endif
  endfor
  return pids
endfunc

func Test_avim_server_remote()
  CheckExecutable git
  CheckExecutable python3
  let repo = s:Repo()
  let buf = s:Start(repo)
  let parent = job_info(term_getjob(buf)).process
  call s:See(buf, 'history 29\_.*size \d\+x\d\+')
  let size = matchstr(s:Screen(buf), 'size \d\+x\d\+')
  " Nothing of it is there before it is asked for.
  call assert_equal([], s:Servers(parent))

  let url = s:Serve(buf)
  if url == ''
    call s:Stop(buf, repo)
    throw 'Skipped: not in a local network'
  endif
  call assert_equal(1, len(s:Servers(parent)))
  call s:Client(url, [
        \ 'stranger',
        \ 'send SIZE 100 50',
        \ 'send OPEN 1 0 0 0',
        \ 'screen size 100x50',
        \ 'send KEY ab',
        \ 'screen > ab',
        \ 'send KEY \r',
        \ 'screen got <ab>',
        \ 'send SAY 1 hello ✓\nthere',
        \ 'said S 1 1',
        \ 'screen got <hello ✓\|there>',
        \ 'send SAY 1 /ask',
        \ 'screen Sure\?',
        \ 'send SAY 1 not an answer',
        \ 'said S 1 0',
        \ 'screen Sure\?',
        \ 'send KEY 2',
        \ "screen answer '2'",
        \ 'send SAY 1 /edit',
        \ 'screen edited',
        \ 'send LIST 1',
        \ 'said I 1',
        \ 'send LOAD 1 pirate',
        \ 'said S 1 loaded',
        \ 'screen agent is pirate',
        \ 'send LOAD 1 broken',
        \ 'said S 1 notloaded',
        \ 'screen agent is none',
        \ 'send CREATE 1 from-phone',
        \ 'said N 2',
        \ 'rows from-phone',
        \ 'send CREATE 1 from-phone',
        \ 'said E ',
        \ 'send OPEN 2 0 0 0',
        \ 'screen size 100x50',
        \ 'send CLOSE 1',
        \ 'said E Session 1',
        \ 'send CLOSE {new}',
        \ 'rows ^1\t[^\n]*$',
        \ 'send CREATE 1 brief',
        \ 'said N ',
        \ 'rows brief',
        \ 'send CLOSE {new}',
        \ 'rows ^1\t[^\n]*$',
        \ ])
  " The user of this computer waits, and nothing is changed by a key.
  call s:See(buf, 'Scan it')
  call term_sendkeys(buf, "\<Esc>")
  call term_sendkeys(buf, 'dd')
  call TermWait(buf, 100)
  call s:See(buf, 'continue locally')
  call assert_equal('', finddir('session-2', repo .. '.sessions'))

  " Back to this computer: the panel has its size, and shows what was done.
  call term_sendkeys(buf, "\<CR>")
  call WaitForAssert({-> assert_notmatch('Remote session', s:Screen(buf))}, 10000)
  call s:See(buf, size)
  call s:See(buf, 'made\.txt')
  call WaitForAssert({-> assert_equal([], s:Servers(parent))}, 5000)
  call term_sendkeys(buf, 'i')
  call s:See(buf, 'Input Mode')
  call term_sendkeys(buf, "typed here\<CR>")
  call s:See(buf, 'got <typed here>')
  call s:Stop(buf, repo)
endfunc

" The other device is told, and a server that dies leaves the sessions alone.
func Test_avim_server_ends()
  CheckExecutable git
  CheckExecutable python3
  let repo = s:Repo()
  let buf = s:Start(repo)
  let parent = job_info(term_getjob(buf)).process
  call s:See(buf, 'size \d\+x\d\+')
  let size = matchstr(s:Screen(buf), 'size \d\+x\d\+')
  let url = s:Serve(buf)
  if url == ''
    call s:Stop(buf, repo)
    throw 'Skipped: not in a local network'
  endif
  let name = tempname()
  call writefile(['send SIZE 60 40', 'send OPEN 1 0 0 0', 'screen size 60x40', 'said X', 'gone'], name, 'D')
  let job = job_start(['python3', fnamemodify('test_avim_server.py', ':p'), 'client', url, name])
  call s:See(buf, '1 device is connected')
  call TermWait(buf, 200)
  call term_sendkeys(buf, "\<CR>")
  call WaitFor({-> filereadable(name .. '.out')}, 15000)
  call assert_equal(['ok'], readfile(name .. '.out'))
  call delete(name .. '.out')
  call WaitForAssert({-> assert_notmatch('Remote session', s:Screen(buf))}, 10000)
  call s:See(buf, size)

  " Another one has another key.
  let again = s:Serve(buf)
  call assert_notequal('', again)
  call assert_notequal(url, again)
  call s:Client(again, ['send SIZE 60 40', 'send OPEN 1 0 0 0', 'screen size 60x40'])
  call system('kill -KILL ' .. s:Servers(parent)[0])
  call s:See(buf, 'The server stopped')
  call s:See(buf, size)
  call term_sendkeys(buf, "\<Esc>")
  call WaitForAssert({-> assert_notmatch('The server stopped', s:Screen(buf))}, 5000)
  call term_sendkeys(buf, 'i')
  call s:See(buf, 'Input Mode')
  call term_sendkeys(buf, "still here\<CR>")
  call s:See(buf, 'got <still here>')
  call s:Stop(buf, repo)
  call WaitForAssert({-> assert_equal([], s:Servers(parent))}, 5000)
endfunc

" The changes and the files can be looked at, and nothing outside of the session.
func Test_avim_server_look()
  CheckExecutable git
  CheckExecutable python3
  let repo = s:Repo()
  call mkdir(repo .. '/sub')
  call writefile(['one', 'two', 'three'], repo .. '/sub/a file.txt')
  call writefile(['gone'], repo .. '/gone.txt')
  call writefile(['same'], repo .. '/same.txt')
  call writefile(['int x; // é𝄞 y', '', 'return "a";', '// vim: ft=python'], repo .. '/code.c')
  call writefile(0z610062, repo .. '/binary')
  call writefile(['secret'], repo .. '-home/secret')
  let git = 'git -C ' .. shellescape(repo)
  call system(git .. ' add -A')
  call system(git .. ' -c user.name=test -c user.email=test@example.com commit -q -m files')
  call writefile(['one', '2', 'three'], repo .. '/sub/a file.txt')
  call delete(repo .. '/gone.txt')
  call writefile(['new'], repo .. '/new.txt')
  call system('ln -s ../' .. fnamemodify(repo, ':t') .. '-home/secret ' .. shellescape(repo .. '/link'))
  call system('ln -s ../' .. fnamemodify(repo, ':t') .. '-home ' .. shellescape(repo .. '/out'))

  let buf = s:Start(repo)
  call s:See(buf, 'history 29\_.*size \d\+x\d\+')
  let url = s:Serve(buf)
  if url == ''
    call s:Stop(buf, repo)
    throw 'Skipped: not in a local network'
  endif
  call s:Client(url, [
        \ 'send DIFF 1',
        \ 'looked ^D 1\n>\|.* D gone\.txt\|.* M sub/a file\.txt\|.*\?\? new\.txt\|.*=\|.*1\t1\tsub/a file\.txt\|\.\|$',
        \ 'send DIR 1 ',
        \ 'looked ^L 1 \n(?=.*\bdsub\|)(?=.*\bfsame\.txt\|)(?!.*d\.git\|).*\|\.\|$',
        \ 'send DIR 1 sub',
        \ 'looked ^L 1 sub\nfa file\.txt\|\.\|$',
        \ 'send FILE 1 D sub/a file.txt',
        \ 'looked ^V 1 D sub/a file\.txt\ndiff\n@@ .*\n one\n-two\n\+2\n three\n$',
        \ 'send FILE 1 D gone.txt',
        \ 'looked \ndiff\n@@ .*\n-gone\n$',
        \ 'send FILE 1 D new.txt',
        \ 'looked \nnew\nnew\n$',
        \ 'send FILE 1 F same.txt',
        \ 'looked \nsame\nsame\n$',
        \ 'send COLOR 1 F code.c',
        \ 'looked ^C 1 F code\.c\n15 3(\w) 4 8(\w)\n0\n11 6\w 1 3\w\n17 17\2\n=(#[0-9a-f]{6}b? ?)+\n$',
        \ 'send COLOR 1 F link',
        \ 'looked ^C 1 F link\n$',
        \ 'send FILE 1 F binary',
        \ 'looked \nbinary\n$',
        \ 'send FILE 1 F link',
        \ 'looked \nno\n$',
        \ 'send FILE 1 F out/secret',
        \ 'looked \nno\n$',
        \ 'send FILE 1 F ../' .. fnamemodify(repo, ':t') .. '-home/secret',
        \ 'looked \nno\n$',
        \ 'send FILE 1 F ' .. repo .. '-home/secret',
        \ 'looked \nno\n$',
        \ 'send FILE 1 F .git/config',
        \ 'looked \nno\n$',
        \ 'send DIR 1 out',
        \ 'looked ^L 1 out\n!\|$',
        \ 'send DIR 1 ..',
        \ 'looked ^L 1 \.\.\n!\|$',
        \ ])
  call s:Stop(buf, repo)
endfunc

" The page shows the menus of the agents as lists to tap.
func Test_avim_server_menus()
  CheckExecutable node

  let app = fnamemodify($VIMRUNTIME, ':p') .. 'autoload/avim/server/app.js'
  let out = system('node test_avim_server.js ' .. shellescape(app) .. ' Xmenus')
  call assert_equal('', out)
  call assert_equal(['done'], readfile('Xmenus'))

  call delete('Xmenus')
endfunc

" vim: shiftwidth=2 sts=2 expandtab foldmethod=marker
