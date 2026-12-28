" The Windows scripts must parse: one syntax error and nothing is installed.
func Test_windows_scripts_parse()
  let files = glob('../../scripts/*/*.ps1', 0, 1)
  call assert_true(len(files) >= 4)

  " "$name:" is read as a variable on a drive, like "$env:PATH", and is a parse
  " error when no name follows.  This is checked without PowerShell too.
  let pat = '\c\$\%(\%(env\|script\|global\|local\|private\|using\):\)\@!\h\w*:\%([^:A-Za-z0-9_?{]\|$\)'
  for file in files
    call assert_equal([], filter(readfile(file), 'v:val =~ pat'), file)
  endfor

  let shell = executable('pwsh') ? 'pwsh' : executable('powershell') ? 'powershell' : ''
  if shell == ''
    return
  endif
  call writefile([
        \ 'foreach ($f in Get-ChildItem ../../scripts/*/*.ps1) {',
        \ '  $errors = $null',
        \ '  [Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$null, [ref]$errors) | Out-Null',
        \ '  foreach ($e in $errors) { "{0}:{1}: {2}" -f $f.Name, $e.Extent.StartLineNumber, $e.Message }',
        \ '}'], 'Xparse.ps1', 'D')
  let out = system(shell .. ' -NoProfile -ExecutionPolicy Bypass -File Xparse.ps1')
  call assert_equal(0, v:shell_error, out)
  call assert_equal('', trim(out))
endfunc

" Tests for ":updatefromsource" and ":ufs": runtime/autoload/avim/update.vim

source util/check.vim
source util/screendump.vim

" A terminal and the installer tools.  The name tests do not need them.
func s:NeedUpdateTools()
  CheckFeature terminal
  CheckUnix
  CheckExecutable bash
  CheckExecutable tar
  CheckExecutable mktemp
endfunc

func Test_updatefromsource_name()
  call assert_equal('updatefromsource', fullcommand('updatefromsource'))
  call assert_equal('updatefromsource', fullcommand('updatef'))
  call assert_equal('ufs', fullcommand('ufs'))
  call assert_equal('ufs', fullcommand('uf'))
  " The name has no capitals, the old spelling is not a command.
  call assert_equal('', fullcommand('updateFromSource'))
  call assert_equal('', fullcommand('updateF'))
  call assert_equal('', fullcommand('UFS'))
  call assert_equal('update', fullcommand('update'))
  call assert_equal('update', fullcommand('up'))
  call assert_equal('update', fullcommand('upd'))
  " ":ufs" follows ":undo" in the command table, so ":u" stays undo.
  call assert_equal('undo', fullcommand('u'))
  call assert_equal('undo', fullcommand('un'))
  call assert_equal('', fullcommand('ufx'))
endfunc

func Test_ufs_not_unix()
  if has('unix')
    throw 'Skipped: :ufs updates aVim on Unix'
  endif
  call assert_fails('ufs', 'EA2: :updatefromsource is only available on Unix')
  call assert_fails('updatefromsource', 'EA2: :updatefromsource is only available on Unix')
endfunc

" The Vim of the tests was not installed by the aVim installer.
func Test_updatefromsource_not_installed()
  call s:NeedUpdateTools()
  messages clear
  call assert_equal('', avim#update#Command())
  call assert_match('not installed by the aVim installer', execute('messages'))
  messages clear
  " :ufs and :uf are the same command.
  ufs
  call assert_match('not installed by the aVim installer', execute('messages'))
  messages clear
  uf
  call assert_match('not installed by the aVim installer', execute('messages'))
  messages clear
endfunc

" Make an install directory with a copy of the Vim that runs the tests, a
" "quick installer" that only leaves traces, and two files.  Returns a
" Dictionary with the names.  The installer does what the real one does, it
" replaces bin/avim.  The new one writes its arguments to "restarted".
func s:MakeInstall(installer_ok)
  let d = {}
  let d.dir = fnamemodify(tempname(), ':p') .. '/'
  let d.home = d.dir .. 'home'
  call mkdir(d.home .. '/bin', 'p')
  call system(['cp', GetVimProg(), d.home .. '/bin/avim'])
  call writefile(['version=0.0.1'], d.home .. '/.avim-install')
  let d.restarted = d.dir .. 'restarted'
  let d.log = d.dir .. 'installer.log'
  let d.one = d.dir .. 'one.txt'
  let d.two = d.dir .. 'two.txt'
  call writefile(['one'], d.one)
  call writefile(['two'], d.two)
  let d.installer = d.dir .. 'quick_install.sh'
  let lines =<< trim END
    #!/usr/bin/env bash
    echo "INSTALLER-RAN prefix=$AVIM_PREFIX"
    echo "prefix=$AVIM_PREFIX" > LOG
  END
  let lines = map(lines, 'substitute(v:val, "LOG", d.log, "")')
  if a:installer_ok
    let lines += [
          \ 'printf "#!/bin/sh\necho \"\$@\" > ' .. d.restarted .. '\n" > "$AVIM_PREFIX/bin/avim"',
          \ 'chmod +x "$AVIM_PREFIX/bin/avim"']
  else
    let lines += ['echo "INSTALLER-FAILED" >&2', 'exit 1']
  endif
  call writefile(lines, d.installer)
  return d
endfunc

" Start the copy of Vim in a terminal window, with the two files.  The
" setup is in $VIMINIT, so that it is also used when the installer fails and
" the copy is started again.  The aVim layout is not wanted.
func s:StartVim(d)
  let init = 'set nocompatible noswapfile viminfo= ttimeout ttimeoutlen=50 | let g:loaded_avim = 1'
        \ .. ' | let g:avim_update_url = "file://' .. a:d.installer .. '"'
  let buf = term_start([a:d.home .. '/bin/avim', a:d.one, a:d.two],
        \ {'term_rows': 20, 'term_cols': 100, 'env': {'VIMINIT': init}})
  call WaitForAssert({-> assert_match('one.txt', term_getline(buf, 20))}, 5000)
  return buf
endfunc

func s:ScreenText(buf)
  return join(map(range(1, 20), 'term_getline(a:buf, v:val)'), "\n")
endfunc

func Test_updatefromsource_yes()
  call s:NeedUpdateTools()
  let d = s:MakeInstall(1)
  let buf = s:StartVim(d)
  " Make the second file the current one, to see that it is opened first.
  call term_sendkeys(buf, ":next\r")
  call term_sendkeys(buf, ":updatefromsource\r")
  call WaitForAssert({-> assert_match('(Y)es, \[N\]o', s:ScreenText(buf))})
  call assert_match('Update aVim from the HEAD of master', s:ScreenText(buf))
  call assert_match('installed in ' .. d.home, s:ScreenText(buf))
  call assert_false(filereadable(d.log))
  call term_sendkeys(buf, 'y')
  call WaitForAssert({-> assert_true(filereadable(d.restarted))}, 10000)
  call assert_equal(['prefix=' .. d.home], readfile(d.log))
  " The files that were open, the current one first.
  call assert_equal([d.two .. ' ' .. d.one], readfile(d.restarted))
  call WaitForAssert({-> assert_equal('finished', term_getstatus(buf))})
  call assert_match('INSTALLER-RAN', s:ScreenText(buf))
  call assert_match('aVim is updated', s:ScreenText(buf))
  call delete(d.dir, 'rf')
  exe 'bwipe! ' .. buf
endfunc

func Test_updatefromsource_no()
  call s:NeedUpdateTools()
  let d = s:MakeInstall(1)
  let buf = s:StartVim(d)
  call term_sendkeys(buf, ":updatefromsource\r")
  call WaitForAssert({-> assert_match('(Y)es, \[N\]o', s:ScreenText(buf))})
  " Enter is the default answer, it is No.
  call term_sendkeys(buf, "\r")
  call WaitForAssert({-> assert_match('aVim: not updated', s:ScreenText(buf))})
  call assert_equal('running', term_getstatus(buf))
  call term_sendkeys(buf, ":updatefromsource\r")
  call WaitForAssert({-> assert_match('(Y)es, \[N\]o', s:ScreenText(buf))})
  call term_sendkeys(buf, "\<Esc>")
  call WaitForAssert({-> assert_match('aVim: not updated', s:ScreenText(buf))})
  call term_sendkeys(buf, ":updatefromsource\r")
  call WaitForAssert({-> assert_match('(Y)es, \[N\]o', s:ScreenText(buf))})
  call term_sendkeys(buf, 'n')
  call WaitForAssert({-> assert_match('aVim: not updated', s:ScreenText(buf))})
  call assert_false(filereadable(d.log))
  call assert_false(filereadable(d.restarted))
  call assert_equal('running', term_getstatus(buf))
  call term_sendkeys(buf, ":qa!\r")
  call WaitForAssert({-> assert_equal('finished', term_getstatus(buf))})
  call delete(d.dir, 'rf')
  exe 'bwipe! ' .. buf
endfunc

" A file with changes would be lost.
func Test_updatefromsource_unsaved_changes()
  call s:NeedUpdateTools()
  let d = s:MakeInstall(1)
  let buf = s:StartVim(d)
  call term_sendkeys(buf, "ixx\<Esc>")
  call term_sendkeys(buf, ":updatefromsource\r")
  call WaitForAssert({-> assert_match('save or discard the changes first: one.txt', s:ScreenText(buf))})
  call assert_notmatch('(Y)es', s:ScreenText(buf))
  call assert_false(filereadable(d.log))
  call assert_equal('running', term_getstatus(buf))
  call term_sendkeys(buf, ":qa!\r")
  call WaitForAssert({-> assert_equal('finished', term_getstatus(buf))})
  call delete(d.dir, 'rf')
  exe 'bwipe! ' .. buf
endfunc

" When the installer fails the version that was there is started again, after
" the message could be read.
func Test_updatefromsource_failure()
  call s:NeedUpdateTools()
  let d = s:MakeInstall(0)
  let buf = s:StartVim(d)
  call term_sendkeys(buf, ":updatefromsource\r")
  call WaitForAssert({-> assert_match('(Y)es, \[N\]o', s:ScreenText(buf))})
  call term_sendkeys(buf, 'y')
  call WaitForAssert({-> assert_match('aVim was not updated', s:ScreenText(buf))}, 10000)
  call assert_match('INSTALLER-FAILED', s:ScreenText(buf))
  call assert_match('Press Enter', s:ScreenText(buf))
  " Waits for Enter, the version before is not started yet.
  sleep 200m
  call assert_false(filereadable(d.restarted))
  call term_sendkeys(buf, "\r")
  " The copy of Vim that was installed before starts, with the files.
  call term_sendkeys(buf, ":args\r")
  call WaitForAssert({-> assert_match('\[' .. d.one .. '\] ' .. d.two, s:ScreenText(buf))}, 5000)
  call assert_equal('running', term_getstatus(buf))
  call term_sendkeys(buf, ":qa!\r")
  call WaitForAssert({-> assert_equal('finished', term_getstatus(buf))})
  call delete(d.dir, 'rf')
  exe 'bwipe! ' .. buf
endfunc

" The update is refused when the directory cannot be written to.
func Test_updatefromsource_not_writable()
  call s:NeedUpdateTools()
  CheckNotRoot
  let d = s:MakeInstall(1)
  let buf = s:StartVim(d)
  call setfperm(d.home .. '/bin', 'r-xr-xr-x')
  call term_sendkeys(buf, ":updatefromsource\r")
  call WaitForAssert({-> assert_match('no permission to write in ' .. d.home, s:ScreenText(buf))})
  call assert_notmatch('(Y)es', s:ScreenText(buf))
  call setfperm(d.home .. '/bin', 'rwxr-xr-x')
  call term_sendkeys(buf, ":qa!\r")
  call WaitForAssert({-> assert_equal('finished', term_getstatus(buf))})
  call delete(d.dir, 'rf')
  exe 'bwipe! ' .. buf
endfunc
