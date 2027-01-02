vim9script

# aVim: ":preview" and <Space>p, a Markdown, Mermaid or HTML file in the
# browser.
#
# Maintainer:	Luiz Parente
# Last Change:	2027 Jan 02
#
# The first preview starts a server, see src/avimpreview.c.  It is a job of this
# editor, it ends when the page is closed and when aVim quits.  The page is
# updated when the file is written, also by something else, such as the agent.
# See ":help avim-preview".

# Where the files of the web page are.
const PAGE_DIR = expand('<script>:p:h') .. '/preview'
# The same files as is_document() and is_html() in src/avimpreview.c.
const SUPPORTED = '\c\.\%(md\|markdown\|mermaid\|mmd\|html\|htm\)$'

var job: any = null_job
var url = ''
# The name of the file that was sent, until the server answers.
var waiting = ''
# The path of that file, and whether another server was started for it.
var asked = ''
var again = false
var changed = false
# ":preview" shows the address.
var verbose = false

def Error(text: string)
  echohl ErrorMsg
  echomsg text
  echohl None
enddef

# ":preview"
export def Command()
  verbose = true
  Show()
enddef

# <Space>p
export def Open()
  verbose = false
  Show()
enddef

# The address of the preview, '' when there is none.
export def Url(): string
  return url
enddef

def Show()
  if has('win32')
    Error('aVim: the preview is not available on MS-Windows')
    return
  endif
  var path = ''
  var nr = 0
  if exists('b:avim_view')
    path = avim#CursorFile()
  elseif &buftype == ''
    nr = bufnr()
    path = expand('%:p')
    if path == ''
      Error('aVim: save the file first, then it can be previewed')
      return
    endif
  endif
  if path == ''
    Error('aVim: there is no file here to preview')
    return
  endif
  if path !~ SUPPORTED
    Error('Preview not supported for this file type.')
    return
  endif
  if !filereadable(path)
    Error(nr == 0 ? 'aVim: ' .. fnamemodify(path, ':t') .. ' is not there'
          : 'aVim: save the file first, then it can be previewed')
    return
  endif
  nr = bufnr('^' .. fnameescape(path) .. '$')
  changed = nr > 0 && getbufvar(nr, '&modified')
  again = false
  Send(resolve(path))
enddef

# The top of the project of the file "path": what a document can show images
# of.  Without a repository it is the directory of the file.
def Root(path: string): string
  var dir = fnamemodify(path, ':h')
  var top = dir
  while true
    if isdirectory(top .. '/.git') || filereadable(top .. '/.git')
      return top
    endif
    var up = fnamemodify(top, ':h')
    if up == top
      break
    endif
    top = up
  endwhile
  var here = resolve(getcwd())
  return stridx(path, here .. '/') == 0 ? here : dir
enddef

def Send(path: string)
  var root = Root(path)
  # With "/" there is no slash to skip.
  var file = strpart(path, root == '/' ? 1 : strlen(root) + 1)
  if path =~ '[[:cntrl:]]'
    Error('aVim: the name of this file has characters that cannot be used')
    return
  endif
  if !Running()
    url = ''
    job = job_start([v:progpath, '--avim-preview'], {
      env: {AVIM_PREVIEW_DIR: PAGE_DIR},
      in_mode: 'nl', out_mode: 'nl', err_io: 'null',
      out_cb: (_, line) => Feed(line),
      exit_cb: (ended, _) => OnExit(ended),
    })
    if job_status(job) != 'run'
      Error('aVim: the preview could not be started')
      return
    endif
  endif
  waiting = fnamemodify(path, ':t')
  asked = path
  try
    ch_sendraw(job, $"ROOT {root}\nSHOW {file}\n")
  catch /^Vim\%((\S\+)\)\=:E63[01]:/
    # It just ended, OnExit() goes on.
  endtry
enddef

def Running(): bool
  return job != null_job && job_status(job) == 'run'
enddef

# A line of the server.
def Feed(line: string)
  var arg = matchstr(line, ' \zs.*')
  if line =~ '^URL '
    url = arg
  elseif line =~ '^FAIL '
    waiting = ''
    Error('aVim: ' .. arg)
  elseif line =~ '^SHOWN ' && waiting != ''
    var name = waiting
    waiting = ''
    Tell(name, str2nr(arg) > 0 || (CanBrowse() && Browse()))
  endif
enddef

# It is shown, or else the user has to open the address.
def Tell(name: string, shown: bool)
  if !shown
    echomsg 'Open ' .. url
    return
  endif
  if verbose
    echomsg 'aVim: preview at ' .. url
    return
  endif
  var text = changed ? ' is in your browser, as it was saved last'
        : ' is in your browser'
  # A long message would wait for a key.
  var room = v:echospace - strlen(text) - 6
  var short = strdisplaywidth(name) <= room ? name
        : '...' .. strcharpart(name, strchars(name) - max([room / 2 - 3, 1]))
  echomsg 'aVim: ' .. short .. text
enddef

# Whether a browser that is opened from here is on the screen of the user.
def CanBrowse(): bool
  if exists('g:Openprg')
    return true
  endif
  if $DISPLAY != '' || $WAYLAND_DISPLAY != '' || $WSL_DISTRO_NAME != ''
    return true
  endif
  return has('mac') && $SSH_CONNECTION == '' && $SSH_TTY == ''
enddef

def Browse(): bool
  try
    dist#vim9#Open(url)
  catch
    return false
  endtry
  return true
enddef

def OnExit(ended: job)
  # Not when another one was started meanwhile.
  if ended != job
    return
  endif
  job = null_job
  url = ''
  if waiting != '' && !again
    # It was about to end, because no page was open.
    again = true
    Send(asked)
  elseif waiting != ''
    waiting = ''
    Error('aVim: the preview stopped')
  endif
enddef

# Only for the tests: stop it at once.
export def Reset()
  if job != null_job
    job_stop(job, 'kill')
  endif
  job = null_job
  url = ''
  waiting = ''
enddef

defcompile
