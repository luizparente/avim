vim9script

# aVim sessions.
#
# Maintainer:	Luiz Parente
# Last Change:	2026 Dec 27
#
# The process on the screen is one session.  The parent owns the terminal and
# pushes the list of sessions.  This script draws that list, asks for the name
# of a new session, which is its git branch, and asks to close this one.  It does not look at another session's
# files.

var rows: list<dict<any>> = []
var pending: list<dict<any>> = []
var in_table = false
var sel = 0
var dialog = 0
var shadow = 0
var stale: list<dict<any>> = []
var in_stale = false
# The parent told this editor to leave, nothing is asked any more.
var leaving = false
# It also said that nothing is restored, the state is not written.
# A session was asked for and is not there yet.
var creating = false
var discard_dialog = 0
var discard_shadow = 0
var discard_yes = false
var discard_cw = 36
const DISCARD_ROWS = 10
var discard_cmd = ''
var discard_go = false
var discard_go_at: list<number> = []
var cw = 36
var last_cmd = ''
var chan: any = 0
var connect_tries = 0
var connect_timer = 0
var saved_t_ve = ''
var cursor_hidden = false

# The number of this session, 0 when this editor is not a session.  Every
# program run inside a session inherits the session variables, such as an
# editor started from the shell for a commit message.  The parent marks the
# editor it started with its own pid, and no other process matches that.
def MyId(): number
  var v = getenv('AVIM_SESSION_ID')
  if type(v) != v:t_string || v == ''
    return 0
  endif
  var owner = getenv('AVIM_SESSION_PID')
  if type(owner) != v:t_string || str2nr(owner) != getpid()
    return 0
  endif
  return str2nr(v)
enddef

def MyName(): string
  var v = getenv('AVIM_SESSION_NAME')
  if type(v) != v:t_string
    return ''
  endif
  return v
enddef

# "aVim" on Session 1.  "aVim  Session N" on every later session.
export def Ribbon(): string
  var id = MyId()
  var name = MyName()
  if id <= 1 || name == '' || name ==# 'Session 1'
    return 'aVim'
  endif
  return 'aVim  ' .. name
enddef

export def LastCmd(): string
  return last_cmd
enddef

export def IsOpen(): bool
  return dialog != 0 && popup_getpos(dialog) != {}
enddef

export def Popup(): number
  return dialog
enddef

def ChannelOpen(): bool
  return type(chan) == v:t_channel && ch_status(chan) ==# 'open'
enddef

# The link to the parent, opened again when it was lost.
def EnsureChannel(): bool
  if ChannelOpen()
    return true
  endif
  if MyId() > 0 && connect_timer == 0
    Connect()
  endif
  return ChannelOpen()
enddef

def Send(line: string): bool
  if !EnsureChannel()
    return false
  endif
  ch_sendraw(chan, line .. "\n")
  return true
enddef

def InGit(): bool
  var out = system('git rev-parse --is-inside-work-tree')
  return v:shell_error == 0 && trim(out) ==# 'true'
enddef

# The longest name the parent takes, in bytes.
const NAME_MAX = 127

# The directory of this session.  The parent makes the new branch from what is
# checked out there, also after ":cd" to another repository.
def MyDir(): string
  var mine = MyId()
  for r in rows
    if r.id == mine && isdirectory(r.worktree)
      return r.worktree
    endif
  endfor
  return getcwd(-1)
enddef

def GitOk(dir: string, args: list<string>): bool
  system('git -C ' .. shellescape(dir) .. ' '
        .. mapnew(args, (_, a) => shellescape(a))->join(' '))
  return v:shell_error == 0
enddef

# Why "name" cannot be the name of a new session in "dir", empty when it can.
# The parent checks again, this answers while the name can still be changed.
# The messages fit in the dialog.
def NameError(name: string, dir: string): string
  if strlen(name) > NAME_MAX
    return 'That name is too long.'
  endif
  if has('win32') && name =~ '[^\x00-\x7f]'
    return 'Use ASCII characters only.'
  endif
  if name =~? '^avim/session-\d\+$'
    return 'That name is reserved by aVim.'
  endif
  if name[0] == '-' || name ==# 'HEAD' || name =~ '[\x01-\x20\x7f]'
        || !GitOk(dir, ['check-ref-format', 'refs/heads/' .. name])
    return 'Not a valid branch name.'
  endif
  # A new session makes its own branch, closing it removes that branch.
  if GitOk(dir, ['show-ref', '--verify', '--quiet', 'refs/heads/' .. name])
    return 'That branch already exists.'
  endif
  return ''
enddef

def Ask(text: string = '', error: string = '')
  if !avim#close#OpenSession('avim#session#Create()', text, error)
    echohl ErrorMsg
    echomsg 'aVim: the window is too small to ask for a session name, use :newsession {name}'
    echohl None
  endif
enddef

def Request(name: string)
  last_cmd = 'CREATE ' .. name
  creating = Send(last_cmd)
enddef

# The answer of the dialog of Ask().
export def Create()
  var name = avim#close#Path()
  var error = NameError(name, MyDir())
  if error != ''
    Ask(name, error)
    return
  endif
  Request(name)
enddef

# ":newsession [name]".  The name is the new git branch.  Without one a dialog
# asks for it.
export def New(name: string = '')
  if !EnsureChannel()
    if !InGit()
      echomsg 'aVim: not a git repository'
      return
    endif
    echomsg 'aVim: sessions start from a terminal'
    return
  endif
  var dir = MyDir()
  if !GitOk(dir, ['rev-parse', '--git-dir'])
    echomsg 'aVim: not a git repository'
    return
  endif
  var typed = trim(name)
  if typed == ''
    Ask()
    return
  endif
  var error = NameError(typed, dir)
  if error != ''
    echohl ErrorMsg
    echomsg 'aVim: ' .. error
    echohl None
    return
  endif
  Request(typed)
enddef

export def Close()
  var id = MyId()
  if id == 0
    echomsg 'aVim: sessions start from a terminal'
    return
  endif
  if id <= 1
    echomsg 'aVim: Session 1 stays open'
    return
  endif
  if !EnsureChannel()
    echomsg 'aVim: this session lost its parent'
    return
  endif
  AskDiscard('close')
enddef

def Attach(id: number)
  last_cmd = 'ATTACH ' .. id
  CloseDialog()
  Send('ATTACH ' .. id)
enddef

export def Cycle(dir: number)
  if len(rows) == 0
    return
  endif
  var cur = 0
  var mine = MyId()
  for i in range(len(rows))
    if (mine > 0 && rows[i].id == mine) || (mine == 0 && rows[i].on)
      cur = i
    endif
  endfor
  var n = len(rows)
  var nxt = (cur + dir) % n
  if nxt < 0
    nxt += n
  endif
  if rows[nxt].id != rows[cur].id
    Attach(rows[nxt].id)
  endif
enddef

def HideCursor()
  if cursor_hidden
    return
  endif
  saved_t_ve = &t_ve
  &t_ve = ''
  cursor_hidden = true
enddef

def ShowCursor()
  if !cursor_hidden
    return
  endif
  &t_ve = saved_t_ve
  cursor_hidden = false
  if exists('*avim#SyncCursor')
    avim#SyncCursor()
  endif
enddef

def CloseDialog()
  if shadow != 0
    popup_close(shadow)
    shadow = 0
  endif
  if dialog != 0
    popup_close(dialog)
    dialog = 0
  endif
  ShowCursor()
enddef

def EnsureType(type: string, pri: number)
  if !empty(prop_type_get(type))
    return
  endif
  if pri > 0
    prop_type_add(type, {highlight: type, priority: pri})
  else
    prop_type_add(type, {highlight: type})
  endif
enddef

def SetupHighlight()
  highlight default AvimDlgNormal ctermfg=252 ctermbg=235 guifg=#abb2bf guibg=#1e2127
  highlight default AvimDlgShadow ctermfg=NONE ctermbg=232 guifg=NONE guibg=#050505
  highlight default AvimDlgDim ctermfg=244 guifg=#7f848e
  avim#colors#DefineDialog()
  EnsureType('AvimDlgTitle', 0)
  EnsureType('AvimDlgDim', 0)
  EnsureType('AvimDlgSel', 100)
  EnsureType('AvimDlgSelNC', 100)
enddef

def RowCount(): number
  return len(rows) == 0 ? 1 : len(rows)
enddef

def DialogRows(): number
  return 4 + RowCount()
enddef

def Measure()
  cw = 28
  for r in rows
    var w = strdisplaywidth(r.name) + 6
    if w > cw
      cw = w
    endif
  endfor
  if cw > &columns - 6
    cw = max([&columns - 6, 10])
  endif
enddef

def Place()
  var outer_w = cw + 4
  var outer_h = DialogRows() + 2
  var line = max([1, (&lines - outer_h) / 2 + 1])
  var col = max([1, (&columns - outer_w) / 2 + 1])
  popup_setoptions(dialog, {line: line, col: col, pos: 'topleft'})
  popup_setoptions(shadow, {
    line: line + 1,
    col: col + 2,
    minwidth: outer_w,
    maxwidth: outer_w,
    minheight: outer_h,
    maxheight: outer_h,
  })
enddef

# Border characters.  The source stays ASCII so this file still compiles
# when 'encoding' is not utf-8.
def BorderChars(): list<string>
  if &encoding == 'utf-8'
    return [nr2char(0x2500), nr2char(0x2502), nr2char(0x2500), nr2char(0x2502),
          nr2char(0x256d), nr2char(0x256e), nr2char(0x256f), nr2char(0x2570)]
  endif
  return ['-', '|', '-', '|', '+', '+', '+', '+']
enddef

def Swatch(r: dict<any>): list<any>
  var type = 'AvimSwatch' .. r.id
  # The color goes into a command.  Only a plain #rrggbb is used.
  var hex = r.accent =~# '^#\x\{6\}$' ? r.accent : '#b7c83d'
  execute 'highlight ' .. type .. ' guifg=' .. hex
        .. ' ctermfg=' .. avim#colors#AccentCterm(r.accent)
  EnsureType(type, 0)
  var cell = &encoding == 'utf-8' ? nr2char(0x2588) : '#'
  return [cell, type]
enddef

# A branch name can be longer than the dialog is wide.  Keep "room" cells.
def Clip(name: string, room: number): string
  if strdisplaywidth(name) <= room
    return name
  endif
  var text = name
  while text != '' && strdisplaywidth(text) > room - 3
    text = strcharpart(text, 0, strchars(text) - 1)
  endwhile
  return text .. '...'
enddef

def Pad(text: string): string
  var dw = strdisplaywidth(text)
  return dw >= cw ? text : text .. repeat(' ', cw - dw)
enddef

def Render()
  if !IsOpen()
    return
  endif
  var mine = MyId()
  var out: list<dict<any>> = []
  add(out, {text: 'Sessions', props: [{col: 1, length: 8, type: 'AvimDlgTitle'}]})
  add(out, {text: '', props: []})
  if len(rows) == 0
    add(out, {text: 'No sessions', props: [{col: 1, length: 11, type: 'AvimDlgDim'}]})
  endif
  for i in range(len(rows))
    var r = rows[i]
    var marked = (mine > 0 && r.id == mine) || (mine == 0 && r.on)
    var lead = marked ? '* ' : '  '
    var cell = Swatch(r)
    # The mark, the name, a space and the cell of its color.
    var name = Clip(r.name, max([cw - 4, 4]))
    var body = lead .. name .. ' ' .. cell[0]
    var text = Pad(body)
    var props: list<dict<any>> = []
    add(props, {col: strlen(lead .. name .. ' ') + 1, length: strlen(cell[0]), type: cell[1]})
    if i == sel
      add(props, {col: 1, length: strlen(text), type: 'AvimDlgSel'})
    endif
    add(out, {text: text, props: props})
  endfor
  add(out, {text: '', props: []})
  var hint = 'Enter attaches   Esc closes'
  add(out, {text: hint, props: [{col: 1, length: strlen(hint), type: 'AvimDlgDim'}]})
  popup_settext(dialog, out)
enddef

def Filter(id: number, key: string): bool
  if key == "\<Down>" || key == 'j'
    if sel < len(rows) - 1
      sel += 1
      Render()
    endif
  elseif key == "\<Up>" || key == 'k'
    if sel > 0
      sel -= 1
      Render()
    endif
  elseif key == "\<CR>" || key == ' '
    if sel >= 0 && sel < len(rows)
      Attach(rows[sel].id)
    endif
  elseif key == "\<Esc>" || key == "\<C-C>"
    CloseDialog()
  endif
  return true
enddef

export def Open()
  if IsOpen()
    Render()
    return
  endif
  SetupHighlight()
  Measure()
  sel = 0
  var mine = MyId()
  for i in range(len(rows))
    if (mine > 0 && rows[i].id == mine) || rows[i].on
      sel = i
    endif
  endfor
  HideCursor()
  dialog = popup_create([''], {
    zindex: 300,
    line: 1,
    col: 1,
    pos: 'topleft',
    minwidth: cw,
    maxwidth: cw,
    minheight: DialogRows(),
    maxheight: DialogRows(),
    wrap: false,
    padding: [0, 1, 0, 1],
    border: [1, 1, 1, 1],
    borderchars: BorderChars(),
    borderhighlight: ['AvimDlgBorder'],
    highlight: 'AvimDlgNormal',
    modal: true,
    mapping: false,
    drag: false,
    filter: Filter,
  })
  if dialog == 0
    ShowCursor()
    return
  endif
  shadow = popup_create([''], {
    zindex: 299,
    pos: 'topleft',
    line: 1,
    col: 1,
    highlight: 'AvimDlgShadow',
    wrap: false,
    focusable: false,
  })
  Place()
  Render()
enddef

export def Apply()
  if !IsOpen()
    return
  endif
  if sel >= len(rows)
    sel = max([len(rows) - 1, 0])
  endif
  Measure()
  popup_setoptions(dialog, {
    minwidth: cw,
    maxwidth: cw,
    minheight: DialogRows(),
    maxheight: DialogRows(),
  })
  Place()
  Render()
enddef

def TakeRow(line: string)
  var parts = split(line, "\t", true)
  if len(parts) < 5
    return
  endif
  add(pending, {
    id: str2nr(parts[0]),
    name: parts[1],
    accent: parts[2] ==# '-' ? '' : parts[2],
    on: parts[3] ==# '1',
    worktree: parts[4],
  })
enddef

export def StaleOpen(): bool
  return avim#quit#Kind() == 'stale'
enddef

export def StalePopup(): number
  return StaleOpen() ? avim#quit#Popup() : 0
enddef

def OpenStale()
  if MyId() > 1
    return
  endif
  var names = mapnew(stale, (_, s) => '  ' .. s.name)
  if !avim#quit#Show({
        kind: 'stale',
        title: 'Stale sessions',
        lead: ['These sessions are still on disk.', 'Restore them?'],
        check: '',
        Body: (_) => ({head: [], items: names}),
        buttons: [[' Restore ', 'restore'], [' Keep for later ', ''],
          [' Delete... ', 'delete']],
        keys: {r: 'restore', y: 'restore', l: '', n: '', d: 'delete'},
        focus: 0,
        Done: OnStale,
      })
    echomsg 'aVim: sessions kept, window too small'
  endif
enddef

def OnStale(what: string, _checked: bool)
  if what == 'restore'
    # Read before the sessions are there: from then on it is written again.
    var saved = StateFile() == '' ? {} : avim#state#Read(StateFile())
    last_cmd = 'RESTORE'
    Send(last_cmd)
    if MyId() == 1
      avim#RestoreSession(saved)
    endif
  elseif what == 'delete'
    last_cmd = 'STALEINFO'
    Send(last_cmd)
  endif
  # Anything else keeps them for later, there is nothing to do.
enddef

# The answer of the parent to "STALEINFO": what deleting would lose.
export def ConfirmStaleDelete(list: list<dict<any>>)
  if !avim#quit#ConfirmDelete('Delete these sessions?',
        'Their worktrees and branches will be deleted:', list,
        (yes: bool) => {
          if yes
            last_cmd = 'DISCARD'
            Send(last_cmd)
          else
            OpenStale()
          endif
        })
    echomsg 'aVim: the window is too small to ask, nothing was deleted'
  endif
enddef

def DiscardCmd(cmd: string): bool
  return cmd == 'qa' || cmd == 'qa!' || cmd == 'wqa' || cmd == 'wqa!'
      || cmd == 'xa' || cmd == 'xa!' || cmd == 'close'
enddef

export def DiscardOpen(): bool
  return discard_dialog != 0 && popup_getpos(discard_dialog) != {}
enddef

def CloseDiscard()
  var id = discard_dialog
  discard_dialog = 0
  if discard_shadow != 0
    popup_close(discard_shadow)
    discard_shadow = 0
  endif
  if id != 0
    popup_close(id)
  endif
  ShowCursor()
enddef

def OnDiscardClose(id: number, _result: any)
  if discard_shadow != 0
    popup_close(discard_shadow)
    discard_shadow = 0
  endif
  if discard_dialog == id
    discard_dialog = 0
  endif
  ShowCursor()
enddef

def FinishDiscard(cmd: string)
  # The quit has to be typed after this filter returns.  Running it nested
  # here returns before the session actually exits.
  if cmd == 'close'
    last_cmd = 'CLOSE'
    if !Send('CLOSE')
      echomsg 'aVim: this session lost its parent'
      return
    endif
    discard_go = true
    discard_go_at = reltime()
    feedkeys(":qa!\<CR>", 'n')
    return
  endif
  if !DiscardCmd(cmd)
    return
  endif
  last_cmd = cmd
  discard_go = true
  discard_go_at = reltime()
  feedkeys(':' .. cmd .. "\<CR>", 'n')
enddef

def AnswerDiscard(yes: bool)
  var cmd = discard_cmd
  discard_cmd = ''
  CloseDiscard()
  if yes
    FinishDiscard(cmd)
  endif
enddef

# The branch that closing this session deletes.  A session that was not named
# is called "Session N", a name cannot have a space in it.
def MyBranch(): string
  var name = MyName()
  if name == '' || name =~# '^Session \d\+$'
    return 'avim/session-' .. MyId()
  endif
  return name
enddef

def RenderDiscard()
  if !DiscardOpen()
    return
  endif
  var out: list<dict<any>> = []
  var title = 'Close session'
  add(out, {text: title, props: [{col: 1, length: strlen(title), type: 'AvimDlgTitle'}]})
  add(out, {text: '', props: []})
  var lead = 'All diffs in this worktree'
  var rest = 'will be discarded, and this'
  var gone = 'branch will be deleted:'
  for text in [lead, rest, gone]
    add(out, {text: text, props: [{col: 1, length: strlen(text), type: 'AvimDlgDim'}]})
  endfor
  add(out, {text: Clip(MyBranch(), discard_cw), props: []})
  add(out, {text: '', props: []})
  var ask = 'Are you sure?'
  add(out, {text: ask, props: []})
  add(out, {text: '', props: []})
  var yes = ' Yes '
  var no = ' No '
  var gap = '    '
  var buttons = yes .. gap .. no
  var lead_n = max([0, (discard_cw - strdisplaywidth(buttons)) / 2])
  var prefix = repeat(' ', lead_n)
  var ytype = discard_yes ? 'AvimDlgBtnFocus' : 'AvimDlgBtn'
  var ntype = discard_yes ? 'AvimDlgBtn' : 'AvimDlgBtnFocus'
  add(out, {text: prefix .. buttons, props: [
        \ {col: lead_n + 1, length: strlen(yes), type: ytype},
        \ {col: lead_n + strlen(yes) + strlen(gap) + 1, length: strlen(no), type: ntype},
        \ ]})
  popup_settext(discard_dialog, out)
enddef

def PlaceDiscard()
  var outer_w = discard_cw + 4
  var outer_h = DISCARD_ROWS + 2
  var line = max([1, (&lines - outer_h) / 2 + 1])
  var col = max([1, (&columns - outer_w) / 2 + 1])
  popup_setoptions(discard_dialog, {line: line, col: col, pos: 'topleft'})
  popup_setoptions(discard_shadow, {
    line: line + 1,
    col: col + 2,
    minwidth: outer_w,
    maxwidth: outer_w,
    minheight: outer_h,
    maxheight: outer_h,
  })
enddef

def DiscardFilter(id: number, key: string): bool
  if key == "\<Left>" || key == "\<Right>" || key == "\<Tab>" || key == "\<S-Tab>"
    discard_yes = !discard_yes
    RenderDiscard()
  elseif key == 'y' || key == 'Y'
    AnswerDiscard(true)
  elseif key == 'n' || key == 'N' || key == "\<Esc>"
    AnswerDiscard(false)
  elseif key == "\<CR>" || key == ' '
    AnswerDiscard(discard_yes)
  endif
  return true
enddef

def OpenDiscard()
  if DiscardOpen()
    RenderDiscard()
    return
  endif
  SetupHighlight()
  EnsureType('AvimDlgBtn', 0)
  EnsureType('AvimDlgBtnFocus', 0)
  # Wide enough for the branch, as far as the screen goes.
  discard_cw = max([36, strdisplaywidth(MyBranch())])
  if discard_cw > &columns - 6
    discard_cw = max([&columns - 6, 20])
  endif
  discard_yes = false
  HideCursor()
  discard_dialog = popup_create([''], {
    zindex: 340,
    line: 1,
    col: 1,
    pos: 'topleft',
    minwidth: discard_cw,
    maxwidth: discard_cw,
    minheight: DISCARD_ROWS,
    maxheight: DISCARD_ROWS,
    wrap: false,
    padding: [0, 1, 0, 1],
    border: [1, 1, 1, 1],
    borderchars: BorderChars(),
    borderhighlight: ['AvimDlgBorder'],
    highlight: 'AvimDlgNormal',
    modal: true,
    mapping: false,
    drag: false,
    filter: DiscardFilter,
    callback: OnDiscardClose,
  })
  if discard_dialog == 0
    ShowCursor()
    return
  endif
  discard_shadow = popup_create([''], {
    zindex: 339,
    pos: 'topleft',
    line: 1,
    col: 1,
    highlight: 'AvimDlgShadow',
    wrap: false,
    focusable: false,
  })
  PlaceDiscard()
  RenderDiscard()
enddef

def AskDiscard(cmd: string)
  if !DiscardCmd(cmd) || DiscardOpen()
    return
  endif
  discard_cmd = cmd
  OpenDiscard()
enddef

# ":updatefromsource": hand a shell command to the parent.  It runs the command
# in the terminal in place of itself, once this editor has exited, so that
# the program the command replaces is not in use.  False when there is no
# parent, then the command has to run from here.
export def Exec(cmd: string): bool
  if MyId() == 0 || !EnsureChannel()
    return false
  endif
  # The command is one line for the parent.
  var line = substitute(cmd, '\\', '\\\\', 'g')
  line = substitute(line, "\n", '\\n', 'g')
  line = substitute(line, "\r", '\\r', 'g')
  if strlen(line) > 60000
    return false
  endif
  return Send('EXEC ' .. line)
enddef

# The popup id of the dialog that asks before a session is closed.
export def DiscardPopup(): number
  return discard_dialog
enddef

# The quit is about to happen.  Session 1 keeps its directory.
export def MarkClosing()
  if MyId() <= 1 || leaving
    return
  endif
  Send('CLOSE')
enddef

# TRUE when ConfirmQuit() is going to ask.
export def AsksToQuit(): bool
  return MyId() > 1
enddef

export def Id(): number
  return MyId()
enddef

export def SendLine(line: string): bool
  last_cmd = line
  return Send(line)
enddef

# TRUE when quitting all of aVim is more than quitting this editor: there are
# other sessions, or this one has a worktree.
export def Many(): bool
  var id = MyId()
  return id > 0 && (id > 1 || len(rows) > 1 || creating) && EnsureChannel()
enddef

# The file of this session's state, also when it is not to be written now.
def StateFile(): string
  var v = getenv('AVIM_SESSION_STATE')
  if MyId() == 0 || type(v) != v:t_string
    return ''
  endif
  return v
enddef

# Where to write the state of this session, '' when not now.  Session 1 has
# one only while there are others: alone, it keeps what was written then.
export def StatePath(): string
  if StaleOpen() || (MyId() == 1 && len(rows) <= 1)
    return ''
  endif
  return StateFile()
enddef

# Whether this editor is a session that is restored, and its saved state.
export def Restored(): bool
  return MyId() > 1 && getenv('AVIM_SESSION_RESTORE') ==# '1'
enddef

export def RestoredState(): dict<any>
  return Restored() ? avim#state#Read(StateFile()) : {}
enddef

# The parent quits all of aVim.
export def Leave()
  leaving = true
  avim#quit#Close()
  CloseDiscard()
  timer_start(0, (_) => {
    execute 'qall!'
  })
enddef

def OnLeave()
  # A deadly signal: Vim has closed the buffers already, and this runs in the
  # signal handler.  Keep the state that was saved while Vim ran.
  if v:dying > 0
    return
  endif
  avim#state#Save()
  if leaving
    # The parent removes a worktree only after this.
    Send('BYE')
  endif
enddef

# 1 when this quit may proceed.  0 when the dialog is asking.
# For Session 1 this quits the other sessions too.
export def ConfirmQuit(cmd: string): bool
  if MyId() == 0 || !DiscardCmd(cmd) || leaving
    return true
  endif
  if MyId() == 1
    # Session 1 quits all of aVim, when there is more than itself.
    if !Many()
      return true
    endif
    var how = cmd =~# '^\(wqa\|xa\)' ? 'save' : cmd =~# '!$' ? 'discard' : ''
    # Not from here, this is called in the middle of the quit command.
    timer_start(0, (_) => avim#quit#Request(how))
    return false
  endif
  if discard_go
    discard_go = false
    # The quit that was typed for the answer runs at once.  When it never got
    # here, a later quit must ask again and not be taken as that answer.
    if reltimefloat(reltime(discard_go_at)) < 5.0
      return true
    endif
  endif
  AskDiscard(cmd)
  return false
enddef

export def Feed(line: string)
  if !in_stale && !in_table && avim#quit#Feed(line)
    return
  endif
  if line ==# 'STALE'
    in_stale = true
    stale = []
    return
  endif
  if in_stale
    if line ==# 'END'
      in_stale = false
      if len(stale) > 0
        OpenStale()
      endif
      return
    endif
    var parts = split(line, "\t", true)
    if len(parts) >= 2
      add(stale, {id: str2nr(parts[0]), name: parts[1]})
    endif
    return
  endif
  if line ==# 'TABLE'
    in_table = true
    pending = []
    return
  endif
  if line ==# 'END'
    in_table = false
    if len(pending) > len(rows)
      creating = false
    endif
    rows = pending
    pending = []
    Apply()
    return
  endif
  if stridx(line, 'ERR ') == 0
    creating = false
    echomsg line[4 : ]
    return
  endif
  if in_table
    TakeRow(line)
  endif
enddef

export def SetRows(lines: list<string>)
  Feed('TABLE')
  for line in lines
    Feed(line)
  endfor
  Feed('END')
enddef

def OnLine(msg: string)
  Feed(msg)
enddef

def TryConnect()
  connect_timer = 0
  var port = getenv('AVIM_SESSION_PORT')
  var token = getenv('AVIM_SESSION_TOKEN')
  var id = getenv('AVIM_SESSION_ID')
  if port == null || port == '' || token == null || id == null
    return
  endif
  try
    chan = ch_open('127.0.0.1:' .. port, {
      mode: 'nl',
      callback: (c, msg) => OnLine(msg),
      waittime: 0,
    })
  catch
    chan = 0
  endtry
  if ChannelOpen()
    Send('HELLO ' .. id .. ' ' .. token)
    Send('SYNC')
    return
  endif
  connect_tries += 1
  if connect_tries < 20
    connect_timer = timer_start(50, (_) => TryConnect())
  endif
enddef

export def Connect()
  var port = getenv('AVIM_SESSION_PORT')
  if port == null || port == '' || MyId() == 0
    return
  endif
  augroup avim_session_state
    autocmd!
    autocmd VimLeavePre * OnLeave()
  augroup END
  if ChannelOpen()
    return
  endif
  connect_tries = 0
  TryConnect()
enddef

export def Reset()
  CloseDialog()
  avim#quit#Reset()
  CloseDiscard()
  leaving = false
  creating = false
  discard_cmd = ''
  discard_go = false
  discard_yes = false
  rows = []
  pending = []
  stale = []
  in_table = false
  in_stale = false
  sel = 0
  last_cmd = ''
  if connect_timer != 0
    timer_stop(connect_timer)
    connect_timer = 0
  endif
enddef
