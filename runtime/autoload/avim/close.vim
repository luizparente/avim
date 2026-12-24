vim9script

# aVim: the dialog for closing a file, or quitting, with changes that are not
# written
#
# Maintainer:	Luiz Parente
# Last Change:	2026 Dec 24
#
# A modal dialog in the middle of the screen with a drop shadow, the same
# shape as the one that closes a session:
#
#   Close file
#
#   a.txt
#
#   You have unsaved changes. Keep them?
#
#      Save     Discard     Cancel
#
# Quitting without such changes has only a title, "Quit aVim?", and the buttons
# Yes and No.
#
# It only asks.  The answer goes to the function that opened it, avim#CloseTab()
# or avim#Quit().  See ":help avim-close-tab" and ":help avim-quit".

# The label of each button and what that function is told, '' for nothing.
const UNSAVED_BUTTONS = [
  [' Save ', 'save'],
  [' Discard ', 'discard'],
  [' Cancel ', ''],
]
const CONFIRM_BUTTONS = [
  [' Yes ', 'yes'],
  [' No ', ''],
]
const GAP = '    '
const QUESTION = 'You have unsaved changes. Keep them?'
const WIDTH = 36

var dialog = 0
var shadow = 0
var focus = 0
var title = ''
var buttons: list<list<string>> = []
var rows = 0
# The names of the files the question is about, empty for Yes and No.
var files: list<string> = []
# The function call for the answer, with "%s" where the answer goes.
var callback = ''
var saved_t_ve = ''
var cursor_hidden = false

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
  avim#SyncCursor()
enddef

export def IsOpen(): bool
  return dialog != 0 && !empty(popup_getpos(dialog))
enddef

export def Popup(): number
  return dialog
enddef

# Close the dialog without an answer.
export def Close()
  if dialog != 0
    popup_close(dialog)
  endif
enddef

# Also called when something else closed the popup.
def OnClose(id: number, _result: any)
  dialog = 0
  if shadow != 0
    popup_close(shadow)
    shadow = 0
  endif
  autocmd! avim_close
  ShowCursor()
enddef

def Answer(what: string)
  Close()
  if what != ''
    # After the filter returned: ":write" can ask a question of its own.
    feedkeys("\<Cmd>call " .. printf(callback, what) .. "\<CR>", 'in')
  endif
enddef

def Filter(id: number, key: string): bool
  var step = 0
  if key == "\<Right>" || key == "\<Tab>"
    step = 1
  elseif key == "\<Left>" || key == "\<S-Tab>"
    step = -1
  elseif key == "\<CR>" || key == ' '
    Answer(buttons[focus][1])
  elseif key == "\<Esc>" || key == "\<C-C>"
    Close()
  elseif empty(files) && key =~ '^[yYnN]$'
    Answer(key ==? 'y' ? 'yes' : '')
  endif
  if step != 0
    focus = (focus + step + len(buttons)) % len(buttons)
    Render()
  endif
  return true
enddef

def Render()
  var name = join(files, ', ')
  if len(files) > 1 && strdisplaywidth(name) > WIDTH
    name = len(files) .. ' files'
  endif
  var width = strlen(join(mapnew(buttons, (_, b) => b[0]), GAP))
  var line = repeat(' ', (WIDTH - width) / 2)
  var props: list<dict<any>> = []
  for i in range(len(buttons))
    var label = buttons[i][0]
    add(props, {col: strlen(line) + 1, length: strlen(label),
          type: i == focus ? 'AvimDlgBtnFocus' : 'AvimDlgBtn'})
    line ..= label .. GAP
  endfor
  var text: list<dict<any>> = [
    {text: title, props: [{col: 1, length: strlen(title), type: 'AvimDlgTitle'}]},
    {text: '', props: []},
  ]
  if !empty(files)
    text += [
      {text: name, props: [{col: 1, length: strlen(name), type: 'AvimDlgDim'}]},
      {text: '', props: []},
      {text: QUESTION, props: []},
      {text: '', props: []},
    ]
  endif
  popup_settext(dialog, text + [{text: line, props: props}])
enddef

def Place()
  var outer_w = WIDTH + 4
  var outer_h = rows + 2
  var line = max([1, (&lines - outer_h) / 2 + 1])
  var col = max([1, (&columns - outer_w) / 2 + 1])
  popup_setoptions(dialog, {line: line, col: col})
  popup_setoptions(shadow, {
    line: line + 1,
    col: col + 2,
    minwidth: outer_w,
    maxwidth: outer_w,
    minheight: outer_h,
    maxheight: outer_h,
  })
enddef

def SetupHighlight()
  highlight default AvimDlgNormal ctermfg=252 ctermbg=235 guifg=#abb2bf guibg=#1e2127
  highlight default AvimDlgShadow ctermfg=NONE ctermbg=232 guifg=NONE guibg=#050505
  highlight default AvimDlgDim ctermfg=244 guifg=#7f848e
  avim#colors#DefineDialog()
  for type in ['AvimDlgTitle', 'AvimDlgDim', 'AvimDlgBtn', 'AvimDlgBtnFocus']
    if empty(prop_type_get(type))
      prop_type_add(type, {highlight: type})
    endif
  endfor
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

# Ask what to do with the changes in the files "names".  "call" is what to call
# with the answer, see "callback".  Return FALSE when the screen is too small for
# the dialog.  Without names the question is only "heading", for Yes and No.
export def Open(heading: string, names: list<string>, call: string): bool
  if IsOpen()
    return true
  endif
  var height = empty(names) ? 3 : 7
  if &columns < WIDTH + 6 || &lines < height + 5
    return false
  endif
  SetupHighlight()
  title = heading
  files = names
  callback = call
  buttons = empty(names) ? CONFIRM_BUTTONS : UNSAVED_BUTTONS
  rows = height
  focus = 0
  HideCursor()
  dialog = popup_create([''], {
    zindex: 300,
    pos: 'topleft',
    line: 1,
    col: 1,
    minwidth: WIDTH,
    maxwidth: WIDTH,
    minheight: rows,
    maxheight: rows,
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
    callback: OnClose,
  })
  if dialog == 0
    ShowCursor()
    return false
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
  augroup avim_close
    autocmd!
    autocmd VimResized * Place()
  augroup END
  Place()
  Render()
  return true
enddef
