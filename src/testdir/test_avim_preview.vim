" Tests for ":preview" and <Space>p: a Markdown, Mermaid or HTML file
" in the browser.

scriptencoding utf-8
source util/check.vim
CheckFeature terminal
CheckUnix

let s:script = fnamemodify('test_avim_preview.py', ':p')

func SetUp()
  " Load it now, the 'runtimepath' of the test is relative.
  call avim#preview#Reset()
  call avim#Stop()
  let $VIMRUNTIME = fnamemodify($VIMRUNTIME, ':p')
  let s:dir = resolve(tempname())
  call mkdir(s:dir .. '/project/docs', 'p')
  call mkdir(s:dir .. '/project/.git')
  " In place of a browser: writes down what it is asked to open.
  call writefile(['#!/bin/sh', 'echo "$1" >> ' .. s:dir .. '/opened'], s:dir .. '/browser')
  call setfperm(s:dir .. '/browser', 'rwxr-xr-x')
  let g:Openprg = s:dir .. '/browser'
endfunc

func TearDown()
  call avim#preview#Reset()
  unlet! g:Openprg
  let $AVIM_PREVIEW_WAIT = ''
  unlet $AVIM_PREVIEW_WAIT
  %bwipe!
  call delete(s:dir, 'rf')
endfunc

func s:Opened()
  return filereadable(s:dir .. '/opened') ? readfile(s:dir .. '/opened') : []
endfunc

" Run ":preview" and return what it says, which comes later.
func s:Preview(pattern)
  messages clear
  preview
  call WaitForAssert({-> assert_match(a:pattern, execute('messages'))})
  return execute('messages')
endfunc

func s:Events()
  return filereadable(s:dir .. '/events') ? readfile(s:dir .. '/events') : []
endfunc

func s:Browser()
  call delete(s:dir .. '/events')
  return job_start(['python3', s:script, 'events', avim#preview#Url(), s:dir .. '/events'])
endfunc

func Test_avim_preview_command()
  call assert_equal('preview', fullcommand('preview'))
  call assert_equal('preview', fullcommand('previe'))
  " These were there first.
  for name in ['prev', 'previ', 'previo', 'previous']
    call assert_equal('previous', fullcommand(name))
  endfor
  call assert_equal('preserve', fullcommand('pre'))
endfunc

func Test_avim_preview_refuses()
  call writefile(['int x;'], s:dir .. '/project/main.c')
  for name in ['main.c', 'missing.txt', 'md', 'a.mdx']
    exe 'edit ' .. s:dir .. '/project/' .. name
    call assert_equal("\nPreview not supported for this file type.", execute('preview'))
  endfor

  " Not written yet.
  enew
  call assert_match('save the file first', execute('preview'))
  exe 'edit ' .. s:dir .. '/project/new.md'
  call assert_match('save the file first', execute('preview'))

  " Not a file.
  new
  set buftype=nofile
  call assert_match('no file here', execute('preview'))

  call assert_equal('', avim#preview#Url())
  call assert_equal([], s:Opened())
endfunc

func Test_avim_preview_server()
  CheckExecutable python3
  let top = s:dir .. '/project'
  call writefile(['# Café'], top .. '/docs/a é#.md')
  call writefile(['plain'], top .. '/docs/plain.md')
  call writefile(['<svg/>'], top .. '/docs/x.svg')
  call writefile(['top'], top .. '/top.md')
  call writefile(['graph TD'], top .. '/DIAGRAM.MMD')
  call writefile(['int x;'], top .. '/main.c')
  call writefile(['no'], top .. '/.git/x.md')
  call mkdir(top .. '/dir.md')
  " These are outside of the project, or look like something else.
  call mkdir(top .. '-out')
  for file in [top .. '-out/secret.md', s:dir .. '/secret.md']
    call writefile(['secret'], file)
  endfor
  call system('cd ' .. top .. ' && ln -s ../secret.md out.md && ln -s ../project-out outdir && ln -s main.c link.png')

  exe 'edit ' .. fnameescape(top .. '/docs/a é#.md')
  let said = s:Preview('preview at http')
  let url = avim#preview#Url()
  call assert_match('^http://127\.0\.0\.1:\d\+/[A-Za-z0-9_-]\{22}/$', url)
  call assert_match('\V' .. url, said)
  call WaitForAssert({-> assert_equal([url], s:Opened())})
  let out = system('python3 ' .. s:script .. ' check ' .. url .. ' ' .. top .. ' 2>&1')
  call assert_equal("ok\n", out)
endfunc

" An HTML file has a port of its own, and can use the files around it.
func Test_avim_preview_html()
  CheckExecutable python3
  let top = s:dir .. '/project'
  for dir in ['web/sub', 'shared', '.hidden']
    call mkdir(top .. '/' .. dir, 'p')
  endfor
  call writefile(['<!DOCTYPE html>', '<!-- <head> -->', "<html a=\">\"><head><meta charset=\"latin1\"><p>\xe9</p>"],
        \ top .. '/web/page.html')
  call writefile(['text'], top .. '/web/bare.htm')
  call writefile(['sub'], top .. '/web/sub/index.html')
  call writefile(['a{}'], top .. '/web/a.css')
  call writefile(['a{}'], top .. '/web/unused.css')
  call writefile(['let b'], top .. '/shared/b c.js')
  call writefile(['0123456789'], top .. '/web/v.mp4', 'b')
  for file in ['/notes.md', '/.env', '/.env.json', '/.hidden/x.js', '/.git/x.json', '/web/key.pem', '/web/noext', '/../secret.json']
    call writefile(['secret'], top .. file)
  endfor
  call system('cd ' .. top .. '/web && ln -s ../../secret.json out.json && ln -s ../.env.json env.json')

  exe 'edit ' .. top .. '/web/page.html'
  call s:Preview('preview at http')
  let out = system('python3 ' .. s:script .. ' html ' .. avim#preview#Url() .. ' ' .. top .. ' 2>&1')
  call assert_equal("ok\n", out)
endfunc

" An open page hears of changes, and goes to the file that is asked for.
func Test_avim_preview_events()
  CheckExecutable python3
  let top = s:dir .. '/project'
  call writefile(['one'], top .. '/a.md')
  call writefile(['two'], top .. '/docs/b c.mermaid')
  let $AVIM_PREVIEW_WAIT = '400'
  exe 'edit ' .. top .. '/a.md'
  call s:Preview('preview at http')
  let job = s:Browser()
  call WaitForAssert({-> assert_equal(['open /T/v/0/a.md', 'file'], s:Events())})

  " Written by this Vim.
  call setline(1, 'changed')
  write
  call WaitForAssert({-> assert_equal(['file', 'file'], s:Events()[1 :])})
  " Something else puts another file in its place.
  call writefile(['again'], top .. '/new')
  call rename(top .. '/new', top .. '/a.md')
  call WaitForAssert({-> assert_equal(['file', 'file', 'file'], s:Events()[1 :])})
  call delete(top .. '/a.md')
  call WaitForAssert({-> assert_equal('gone', s:Events()[-1])})
  call writefile(['back'], top .. '/a.md')
  call WaitForAssert({-> assert_equal(['gone', 'file'], s:Events()[-2 :])})

  " No second page is opened.
  let url = avim#preview#Url()
  exe 'edit! ' .. fnameescape(top .. '/docs/b c.mermaid')
  call s:Preview('preview at http')
  call WaitForAssert({-> assert_equal(['go /T/v/0/docs/b%20c.mermaid', 'open /T/v/0/docs/b%20c.mermaid', 'file'],
        \ s:Events()[-3 :])})
  " It is there already, also with changes that are not written.
  call setline(1, 'not written')
  messages clear
  call avim#preview#Open()
  call WaitForAssert({-> assert_match('b c.mermaid is in your browser, as it was saved last', execute('messages'))})
  call assert_equal('file', s:Events()[-1])
  call assert_equal([url], s:Opened())
  call assert_equal(url, avim#preview#Url())

  " The server ends when the page is closed, not before.
  sleep 600m
  call assert_equal(url, avim#preview#Url())
  call job_stop(job)
  call WaitForAssert({-> assert_equal('', avim#preview#Url())})

  " One that stops before it answers is replaced.
  call s:Preview('preview at http')
  let url = avim#preview#Url()
  let pid = s:Servers()[0]
  call system('kill -STOP ' .. pid)
  messages clear
  preview
  call system('kill -KILL ' .. pid)
  call WaitForAssert({-> assert_match('preview at http', execute('messages'))})
  call assert_notequal(url, avim#preview#Url())
  call assert_notmatch('stopped', execute('messages'))
  call WaitForAssert({-> assert_equal('', avim#preview#Url())})
  call delete(s:dir .. '/opened')

  " The next one is another one.
  call s:Preview('preview at http')
  call assert_notequal(url, avim#preview#Url())
  call WaitForAssert({-> assert_equal(1, len(s:Opened()))})
  " Nobody opens the page.
  call WaitForAssert({-> assert_equal('', avim#preview#Url())})
endfunc

" Without a screen the address is shown.
func Test_avim_preview_no_browser()
  unlet g:Openprg
  let save = [$DISPLAY, $WAYLAND_DISPLAY, $WSL_DISTRO_NAME, $SSH_TTY]
  let [$DISPLAY, $WAYLAND_DISPLAY, $WSL_DISTRO_NAME, $SSH_TTY] = ['', '', '', '/dev/pts/1']
  call writefile(['one'], s:dir .. '/project/a.md')
  exe 'edit ' .. s:dir .. '/project/a.md'
  messages clear
  call avim#preview#Open()
  call WaitForAssert({-> assert_match('Open http://127', execute('messages'))})
  let [$DISPLAY, $WAYLAND_DISPLAY, $WSL_DISTRO_NAME, $SSH_TTY] = save
endfunc

" The pids of the servers that "top" started, or a process below it.
func s:Servers(top = getpid())
  let parent = {}
  let pids = []
  for line in systemlist('ps -A -o pid= -o ppid= -o args=')
    let item = matchlist(line, '^\s*\(\d\+\)\s\+\(\d\+\)\s\(.*\)')
    if empty(item)
      continue
    endif
    let parent[item[1]] = item[2]
    if item[3] =~ '--avim-preview$'
      call add(pids, item[1])
    endif
  endfor
  let found = []
  for pid in pids
    let up = pid
    while up != a:top && has_key(parent, up)
      let up = parent[up]
    endwhile
    if up == a:top
      call add(found, pid)
    endif
  endfor
  return found
endfunc

" With an aVim in a terminal {{{1

func s:Screen(buf)
  return join(map(range(1, 40), {_, l -> term_getline(a:buf, l)}), "\n")
endfunc

func s:See(buf, pattern)
  call WaitForAssert({-> assert_match(a:pattern, s:Screen(a:buf))}, 15000)
endfunc

func Test_avim_preview_key()
  CheckExecutable git
  let top = s:dir .. '/project'
  call delete(top .. '/.git', 'rf')
  call writefile(['one two'], top .. '/a.md')
  call writefile(['int x;'], top .. '/b.c')
  call writefile(['three'], top .. '/docs/c.md')
  call system('git -C ' .. top .. ' init -q')
  call mkdir(s:dir .. '/home')
  let buf = term_start([fnamemodify(GetVimProg(), ':p'), '-u', 'NORC', '-N', '-U', 'NONE', '-i', 'NONE',
        \ '--cmd', 'set t_u7= timeoutlen=300',
        \ '--cmd', 'let g:avim_harness = "cat"',
        \ '--cmd', 'let g:avim_explorer = "files"',
        \ '--cmd', 'let g:Openprg = "' .. g:Openprg .. '"', 'a.md'], #{
        \ cwd: top, term_rows: 40, term_cols: 140, env: #{HOME: s:dir .. '/home'}})
  let parent = job_info(term_getjob(buf)).process
  call s:See(buf, 'one two')
  call s:See(buf, 'b\.c')
  call term_sendkeys(buf, "\<Esc>")
  call TermWait(buf, 100)
  call assert_equal([], s:Opened())
  call assert_equal([], s:Servers(parent))

  " In the file.
  call term_sendkeys(buf, ' m')
  call TermWait(buf, 100)
  call term_sendkeys(buf, ' p')
  call s:See(buf, 'a\.md is in your browser')
  call WaitForAssert({-> assert_equal(1, len(s:Opened()))})
  call assert_equal(1, len(s:Servers(parent)))
  let server = s:Servers(parent)[0]

  " In the File Explorer: a directory, and a file that is not supported.
  call term_sendkeys(buf, ' f')
  call TermWait(buf, 200)
  call term_sendkeys(buf, 'gg')
  call term_sendkeys(buf, "/docs\<CR> p")
  call s:See(buf, 'no file here to preview')
  call term_sendkeys(buf, "/b\\.c\<CR> p")
  call s:See(buf, 'Preview not supported for this file type\.')
  call term_sendkeys(buf, "/[^.]a\\.md\<CR> p")
  call s:See(buf, 'a\.md is in your browser')
  " Nothing was opened or changed there.
  call assert_notmatch('int x', s:Screen(buf))

  " The agent is not a file.
  call term_sendkeys(buf, ' m')
  call TermWait(buf, 100)
  call term_sendkeys(buf, "\<S-Tab>")
  call TermWait(buf, 200)
  call term_sendkeys(buf, ' p')
  call s:See(buf, 'no file here to preview')

  " The server ends with the editor.
  call system('kill -TERM ' .. parent)
  call WaitForAssert({-> assert_match('finished', term_getstatus(buf))}, 10000)
  call WaitForAssert({-> assert_equal('', trim(system('ps -p ' .. server .. ' -o args= | grep avim-preview')))}, 5000)
  exe buf .. 'bwipe!'
  call delete(top .. '.sessions', 'rf')
endfunc

func Test_avim_preview_user_mapping()
  let g:avim_harness = &shell
  nnoremap <Space>p :let g:mine = 1<CR>
  call avim#Setup()
  call assert_match('g:mine', maparg('<Space>p', 'n'))
  call avim#Release()
  nunmap <Space>p
  unlet g:avim_harness
endfunc

func Test_avim_preview_markdown()
  CheckExecutable node

  let markdown = $VIMRUNTIME .. '/autoload/avim/preview/markdown.js'
  let out = system('node test_avim_preview.js ' .. shellescape(markdown) .. ' Xmarkdown')
  call assert_equal('', out)
  call assert_equal(['done'], readfile('Xmarkdown'))

  call delete('Xmarkdown')
endfunc

" vim: shiftwidth=2 sts=2 expandtab foldmethod=marker
