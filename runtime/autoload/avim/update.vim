vim9script

# aVim: update from the source on GitHub
#
# Maintainer:	Luiz Parente
# Last Change:	2026 Dec 17
#
# ":updatefromsource" and ":ufs" call Command() below.  It checks that an
# update can work, asks to press Y or N, and returns a shell command.  Vim
# then exits like ":qall!" does and runs that command in the same terminal,
# in place of itself:
#
#   1. The quick installer of the HEAD of the master branch is downloaded.
#      It downloads the source, builds it and installs it in the directory
#      aVim runs from, the same as when you installed aVim.
#   2. aVim is started again, with the files that were open.  When the update
#      failed that is the version that was installed before, see
#      scripts/install/install.sh.
#
# Doing it with Vim gone has a good side: the progress bar and the questions of
# the installer, such as the one for the password of sudo, work in the terminal
# as usual, and nothing replaces files that a running Vim uses.
#
# See ":help :updatefromsource".

# Where the quick installer is, see 'g:avim_update_url'.
const DEFAULT_URL = 'https://raw.githubusercontent.com/luizparente/avim/master/scripts/quick_install/quick_install.sh'

# Run by "sh -c".  The arguments are the install directory, the URL of the
# quick installer, and the files to open.
const RUNNER =<< trim END
  prefix=$1; url=$2; shift 2
  fetch() {
    if command -v curl >/dev/null 2>&1; then curl -fsSL "$1" -o "$2"; else wget -q "$1" -O "$2"; fi
  }
  printf '\n==> Updating aVim in %s from the HEAD of master\n' "$prefix"
  ok=0
  if tmp=$(mktemp -d "${TMPDIR:-/tmp}/avim-update.XXXXXX"); then
    if fetch "$url" "$tmp/quick_install.sh"; then
      AVIM_PREFIX=$prefix bash "$tmp/quick_install.sh" && ok=1
    else
      echo "error: could not download $url" >&2
    fi
    rm -rf "$tmp"
  else
    echo "error: cannot make a temporary directory" >&2
  fi
  if [ "$ok" = 1 ]; then
    printf '\naVim is updated.  Starting it again.\n'
  else
    printf '\naVim was not updated.  The version that was installed before is started again.\nPress Enter to continue '
    read dummy
  fi
  exec "$prefix/bin/avim" "$@"
END

def Fail(msg: string)
  echohl ErrorMsg
  echomsg 'aVim: ' .. msg
  echohl None
enddef

# The directory this aVim was installed in by the aVim installer, or an empty
# string.  The installer leaves a file in it, and puts the program in "bin".
def InstallDir(): string
  var exe = v:progpath
  # Without /proc, as on macOS, v:progpath is the bare name the shell ran,
  # such as "avim": look it up in $PATH the way the shell did.
  if exe != '' && exe !~ '[/\\]'
    var found = exepath(exe)
    if found != ''
      exe = found
    endif
  endif
  exe = resolve(fnamemodify(exe, ':p'))
  if fnamemodify(exe, ':h:t') != 'bin'
    return ''
  endif
  var dir = fnamemodify(exe, ':h:h')
  return filereadable(dir .. '/.avim-install') ? dir : ''
enddef

# The names of the files that are open, the one that is shown first.  They
# are opened again as tabs of the Main Panel after the update.
def OpenFiles(): list<string>
  var files: list<string> = []
  var current = fnamemodify(bufname('%'), ':p')
  for b in getbufinfo({buflisted: 1})
    if getbufvar(b.bufnr, '&buftype') != '' || b.name == ''
      continue
    endif
    var name = fnamemodify(b.name, ':p')
    if filereadable(name) && index(files, name) < 0
      add(files, name)
    endif
  endfor
  var at = index(files, current)
  if at > 0
    files = [files[at]] + files[0 : at - 1] + files[at + 1 :]
  endif
  return files
enddef

# Called by ":updatefromsource" and ":ufs".  Returns the shell command that
# updates aVim and starts it again, or an empty string when it is not going
# to happen: an error was given, or the answer was no.
export def Command(): string
  var dir = InstallDir()
  if empty(dir)
    Fail('cannot update: this aVim was not installed by the aVim installer (scripts/install/install.sh)')
    return ''
  endif
  if has('gui_running')
    Fail('cannot update: the installer needs a terminal, start aVim in one')
    return ''
  endif
  for tool in ['bash', 'tar', 'mktemp']
    if !executable(tool)
      Fail('cannot update: ' .. tool .. ' was not found')
      return ''
    endif
  endfor
  if !executable('curl') && !executable('wget')
    Fail('cannot update: neither curl nor wget was found')
    return ''
  endif
  if filewritable(dir) != 2 || filewritable(dir .. '/bin') != 2
    Fail('cannot update: no permission to write in ' .. dir)
    return ''
  endif

  var unsaved = getbufinfo({bufmodified: 1})
      ->filter((_, b) => index(['', 'acwrite'], getbufvar(b.bufnr, '&buftype')) >= 0)
  if !empty(unsaved)
    var names = mapnew(unsaved, (_, b) => b.name == '' ? '[No Name]' : fnamemodify(b.name, ':t'))
    Fail('not updated, save or discard the changes first: ' .. join(names[0 : 2], ', ') ..
        (len(names) > 3 ? ' and ' .. (len(names) - 3) .. ' more' : ''))
    return ''
  endif

  var msg = "Update aVim from the HEAD of master?\n\n"
      .. "It is downloaded, built from source and installed in " .. dir .. ", replacing this version.\n"
      .. "aVim closes while that runs, so the Agent and the Built-In Terminal end.\n"
      .. "Then it starts again, with the files that are open now."
  if confirm(msg, "&Yes\n&No", 2) != 1
    redraw
    echo 'aVim: not updated'
    return ''
  endif

  var args = [dir, get(g:, 'avim_update_url', DEFAULT_URL)] + OpenFiles()
  return 'exec sh -c ' .. shellescape(join(RUNNER, "\n")) .. ' sh '
      .. join(mapnew(args, (_, a) => shellescape(a)), ' ')
enddef
