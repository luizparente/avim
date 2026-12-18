vim9script

# aVim sessions.
#
# Maintainer:	Luiz Parente
# Last Change:	2026 Dec 17
#
# The process on the screen is one session.  The parent owns the terminal and
# pushes the list of sessions.  This script draws that list, asks for a new
# session, and asks to close this one.  It does not look at another session's
# files.

var rows: list<dict<any>> = []
var pending: list<dict<any>> = []
var in_table = false
var sel = 0
var dialog = 0
var shadow = 0
var cw = 36
var last_cmd = ''
var chan: any = 0
var connect_tries = 0
var connect_timer = 0
var saved_t_ve = ''
var cursor_hidden = false

def MyId(): number
  var v = getenv('AVIM_SESSION_ID')
  if type(v) != v:t_string || v == ''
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

def Send(line: string): bool
  if !ChannelOpen()
    return false
  endif
  ch_sendraw(chan, line .. "\n")
  return true
enddef

def InGit(): bool
  var out = system('git rev-parse --is-inside-work-tree')
  return v:shell_error == 0 && trim(out) ==# 'true'
enddef

export def New()
  last_cmd = 'CREATE'
  if ChannelOpen()
    Send('CREATE')
    return
  endif
  if !InGit()
    echomsg 'aVim: not a git repository'
    return
  endif
  echomsg 'aVim: sessions start from a terminal'
enddef

export def Close()
  last_cmd = 'CLOSE'
  if MyId() <= 1
    echomsg 'aVim: Session 1 stays open'
    return
  endif
  if !Send('CLOSE')
    echomsg 'aVim: Session 1 stays open'
    return
  endif
  exe 'qa!'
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

def Swatch(r: dict<any>): list<any>
  var type = 'AvimSwatch' .. r.id
  var hex = r.accent == '' ? '#b7c83d' : r.accent
  execute 'highlight ' .. type .. ' guifg=' .. hex
        .. ' ctermfg=' .. avim#colors#AccentCterm(r.accent)
  EnsureType(type, 0)
  var cell = &encoding == 'utf-8' ? '█' : '#'
  return [cell, type]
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
    var body = lead .. r.name .. ' ' .. cell[0]
    var text = Pad(body)
    var props: list<dict<any>> = []
    add(props, {col: strlen(lead .. r.name .. ' ') + 1, length: strlen(cell[0]), type: cell[1]})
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
    borderchars: &encoding == 'utf-8'
          ? ['─', '│', '─', '│', '╭', '╮', '╯', '╰']
          : ['-', '|', '-', '|', '+', '+', '+', '+'],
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

export def Feed(line: string)
  if line ==# 'TABLE'
    in_table = true
    pending = []
    return
  endif
  if line ==# 'END'
    in_table = false
    rows = pending
    pending = []
    Apply()
    return
  endif
  if stridx(line, 'ERR ') == 0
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
  if port == null || port == ''
    return
  endif
  if ChannelOpen()
    return
  endif
  connect_tries = 0
  TryConnect()
enddef

export def Reset()
  CloseDialog()
  rows = []
  pending = []
  in_table = false
  sel = 0
  last_cmd = ''
  if connect_timer != 0
    timer_stop(connect_timer)
    connect_timer = 0
  endif
enddef
