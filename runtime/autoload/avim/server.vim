vim9script

# aVim: ":startserver", the sessions on a phone or on another computer.
#
# Maintainer:	Luiz Parente
# Last Change:	2027 Jan 01
#
# The parent starts the server, see src/avimserver.c, and tells every session
# what it does.  While it runs the other device has the control: each session
# shows a dialog that takes all keys, until its button is pressed.  The agents
# keep working here.  See ":help avim-server".

const WIDTH = 46
# Where the files of the web page are.
const PAGE_DIR = expand('<script>:p:h') .. '/server'

# '' when there is no server, otherwise 'progress', 'up' or 'fail'.
var state = ''
var percent = 0
var text = ''
var url = ''
# The rows of the QR code, each character is two modules.
var code: list<string> = []
var devices = 0
var relay = ''

var dialog = 0
var shadow = 0
# The panel to go back to.
var came_from = ''
var saved_t_ve = ''
var cursor_hidden = false

export def State(): string
  return state
enddef

export def Popup(): number
  return dialog
enddef

export def Url(): string
  return url
enddef

# ":startserver"
export def Start()
  if avim#session#Id() == 0
    echomsg 'aVim: the server starts from a terminal'
    return
  endif
  if state == 'progress' || state == 'up'
    return
  endif
  var port: any = get(g:, 'avim_server_port', 0)
  if type(port) != v:t_number || port < 0 || port > 65535
    echohl ErrorMsg
    echomsg 'aVim: g:avim_server_port is not the number of a port'
    echohl None
    return
  endif
  if !avim#session#SendLine($'SERVE {port} {PAGE_DIR}')
    echomsg 'aVim: this session lost its parent'
  endif
enddef

# A line of the parent, without the "SERVER " in front.  The last one of them
# says what the server does.
export def Feed(line: string)
  var word = matchstr(line, '^\a\+')
  var arg = matchstr(line, '^\a\+ \zs.*')
  if word == 'relay'
    # Where the helper of the Agent sends what is on its screen.
    if arg != relay
      relay = arg
      avim#Remote(arg)
    endif
    return
  elseif word == 'url'
    url = arg
    return
  elseif word == 'qr'
    code = Rows(arg)
    return
  endif
  if word == 'progress'
    percent = str2nr(arg)
    text = matchstr(arg, '^\d\+ \zs.*')
  elseif word == 'up'
    devices = str2nr(arg)
  elseif word == 'fail'
    text = arg
  endif
  if word == 'off' || word == 'fail'
    url = ''
    code = []
    devices = 0
    if relay != ''
      relay = ''
      avim#Remote('')
    endif
  endif
  state = word == 'off' ? '' : word
  # Not from the channel callback: the cursor may be in a terminal.
  timer_start(0, (_) => Update())
enddef

# The QR code as text: half blocks, black on white with a white border.  "arg"
# is the number of modules in a row, and the modules in hexadecimal.
def Rows(arg: string): list<string>
  var size = str2nr(arg)
  var hex = matchstr(arg, ' \zs\x\+')
  if size < 21 || strlen(hex) * 4 < size * size || &encoding != 'utf-8'
        || strdisplaywidth(nr2char(0x2580)) != 1
    return []
  endif
  var Dark = (row: number, col: number): bool => {
    if row < 0 || col < 0 || row >= size || col >= size
      return false
    endif
    var at = row * size + col
    return and(str2nr(hex[at / 4], 16), 8 >> (at % 4)) != 0
  }
  # both light, the lower one dark, the upper one dark, both dark
  var chars = [' ', nr2char(0x2584), nr2char(0x2580), nr2char(0x2588)]
  var out: list<string> = []
  for row in range(-4, size + 3, 2)
    var line = ''
    for col in range(-4, size + 3)
      line ..= chars[(Dark(row, col) ? 2 : 0) + (Dark(row + 1, col) ? 1 : 0)]
    endfor
    add(out, line)
  endfor
  return out
enddef

def Wrap(what: string, room: number): list<string>
  var out: list<string> = []
  var line = ''
  for word in split(what)
    if line == ''
      line = word
    elseif strdisplaywidth(line .. ' ' .. word) <= room
      line ..= ' ' .. word
    else
      add(out, line)
      line = word
    endif
  endfor
  add(out, line)
  return out
enddef

def Button(): string
  return state == 'up' ? ' Close remote session and continue locally '
        : state == 'progress' ? ' Cancel ' : ' Close '
enddef

# The lines of the dialog, "width" wide.  With a higher "level" it is less
# high, for a small window.
def Build(width: number, level: number): list<dict<any>>
  var out: list<dict<any>> = []
  var Add = (what: string, type: string, center: bool = false) => {
    if what == '' && level > 0
      return
    endif
    var left = center ? max([0, (width - strdisplaywidth(what)) / 2]) : 0
    add(out, {text: repeat(' ', left) .. what, props: type == '' ? []
          : [{col: left + 1, length: strlen(what), type: type}]})
  }
  Add(state == 'up' ? 'Remote session' : 'Start the server', 'AvimDlgTitle')
  Add('', '')
  if state == 'progress'
    for line in Wrap(text, width)
      Add(line, '')
    endfor
    Add('', '')
    var full = width * min([percent, 100]) / 100
    add(out, {text: repeat(' ', width), props:
          (full > 0 ? [{col: 1, length: full, type: 'AvimDlgBtnFocus'}] : [])
          + (full < width ? [{col: full + 1, length: width - full,
              type: 'AvimDlgBtn'}] : [])})
    Add($'{percent}%', 'AvimDlgDim')
  elseif state == 'fail'
    for line in Wrap(text, width)
      Add(line, '')
    endfor
  else
    if level < 3
      for line in Wrap('Your sessions are on another device now.'
            .. (level < 2 ? '  The agents keep working on this computer, '
            .. 'and the panels here wait.' : ''), width)
        Add(line, '')
      endfor
    endif
    Add('', '')
    if level < 4 && !empty(code)
      for line in code
        Add(line, 'AvimDlgQr', true)
      endfor
    else
      for line in Wrap(empty(code) ? 'Open this address on your phone:'
            : 'Make this window higher to see the QR code, or open this '
            .. 'address on your phone:', width)
        Add(line, '')
      endfor
    endif
    Add('', '')
    if level < 3 || level > 3
      # A long one is cut into lines, it has no blanks.
      for at in range(0, strlen(url) - 1, width)
        Add(strpart(url, at, width), 'AvimDlgDim', true)
      endfor
    endif
    Add(devices == 0 ? 'Scan it with a phone in the same network'
          : devices == 1 ? '1 device is connected'
          : $'{devices} devices are connected',
          devices == 0 ? 'AvimDlgDim' : 'AvimDlgTitle', true)
  endif
  Add('', '')
  Add(Button(), 'AvimDlgBtnFocus', true)
  return out
enddef

def Render()
  if dialog == 0
    return
  endif
  var width = min([max([WIDTH, strlen(url)]), max([&columns - 6, 20])])
  var lines: list<dict<any>> = []
  for level in range(5)
    lines = Build(width, level)
    if len(lines) + 2 <= &lines
      break
    endif
  endfor
  popup_setoptions(dialog, {minwidth: width, maxwidth: width,
    minheight: len(lines), maxheight: len(lines)})
  popup_settext(dialog, lines)
  var outer_w = width + 4
  var outer_h = len(lines) + 2
  var row = max([1, (&lines - outer_h) / 2 + 1])
  var col = max([1, (&columns - outer_w) / 2 + 1])
  popup_setoptions(dialog, {line: row, col: col, pos: 'topleft'})
  popup_setoptions(shadow, {line: row + 1, col: col + 2,
    minwidth: outer_w, maxwidth: outer_w,
    minheight: outer_h, maxheight: outer_h})
enddef

# Every key is for the dialog.  Only its button closes a session that is on
# another device: nobody may be at this computer, and a key that was hit by
# accident must not take the sessions away from that.
def Filter(_: number, key: string): bool
  if key == "\<CR>" || key == ' ' || key == "\<NL>"
        || (state != 'up' && (key == "\<Esc>" || key == "\<C-C>"))
    avim#session#SendLine('UNSERVE')
  endif
  return true
enddef

# CTRL-C closes every popup.  At once, so that no key gets past it.
def OnClose(id: number, _result: any)
  if id == dialog
    dialog = 0
    Update()
  endif
enddef

def SetupHighlight()
  highlight default AvimDlgNormal ctermfg=252 ctermbg=235 guifg=#abb2bf guibg=#1e2127
  highlight default AvimDlgShadow ctermfg=NONE ctermbg=232 guifg=NONE guibg=#050505
  highlight default AvimDlgDim ctermfg=244 guifg=#7f848e
  # A phone wants it black on white, whatever the colors are.
  highlight default AvimDlgQr ctermfg=16 ctermbg=231 guifg=#000000 guibg=#ffffff
  avim#colors#DefineDialog()
  for type in ['AvimDlgTitle', 'AvimDlgDim', 'AvimDlgBtn', 'AvimDlgBtnFocus',
      'AvimDlgQr']
    if empty(prop_type_get(type))
      prop_type_add(type, {highlight: type})
    endif
  endfor
enddef

def Open()
  # Another dialog would be under this one and get the keys after it.
  avim#quit#Close()
  avim#session#CloseDialog()
  came_from = avim#RemoteBegin()
  SetupHighlight()
  var chars = &encoding == 'utf-8'
        ? [nr2char(0x2500), nr2char(0x2502), nr2char(0x2500), nr2char(0x2502),
          nr2char(0x256d), nr2char(0x256e), nr2char(0x256f), nr2char(0x2570)]
        : ['-', '|', '-', '|', '+', '+', '+', '+']
  if !cursor_hidden
    saved_t_ve = &t_ve
    &t_ve = ''
    cursor_hidden = true
  endif
  dialog = popup_create([''], {
    zindex: 400, line: 1, col: 1, pos: 'topleft',
    minwidth: WIDTH, maxwidth: WIDTH, wrap: false,
    padding: [0, 1, 0, 1], border: [1, 1, 1, 1], borderchars: chars,
    borderhighlight: ['AvimDlgBorder'], highlight: 'AvimDlgNormal',
    modal: true, mapping: false, drag: false,
    filter: Filter, callback: OnClose,
  })
  shadow = popup_create([''], {zindex: 399, pos: 'topleft', line: 1, col: 1,
    highlight: 'AvimDlgShadow', wrap: false, focusable: false})
  augroup avim_server
    autocmd!
    autocmd VimResized * timer_start(0, (_) => Render())
  augroup END
  # See avim#quit#Show().
  feedkeys("\<Ignore>", 'n')
enddef

export def Close()
  autocmd! avim_server
  var id = dialog
  dialog = 0
  if shadow != 0
    popup_close(shadow)
    shadow = 0
  endif
  if id != 0
    popup_close(id)
  endif
  if cursor_hidden
    &t_ve = saved_t_ve
    cursor_hidden = false
    avim#SyncCursor()
  endif
enddef

# Show what the server does now.
def Update()
  if state == ''
    if dialog != 0 || cursor_hidden
      Close()
      avim#RemoteEnd(came_from)
      # Vim waits for a key as the dialog wanted it, without mappings.
      feedkeys("\<Ignore>", 'n')
    endif
    return
  endif
  if dialog == 0
    if shadow != 0
      popup_close(shadow)
      shadow = 0
    endif
    Open()
  endif
  Render()
enddef

export def Reset()
  state = ''
  url = ''
  code = []
  relay = ''
  devices = 0
  Close()
enddef

augroup avim_server
augroup END

defcompile
