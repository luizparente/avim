vim9script

# aVim: the dialog for closing a file, or quitting, with changes that are not
# written, the one that asks for the name of a new file and the one that asks
# before a file or directory is deleted
#
# Maintainer:	Luiz Parente
# Last Change:	2026 Dec 31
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
# Yes and No.  So has undoing a change in a file.  When quitting loses something
# else, that is told above the buttons, and No or Cancel has the focus.
#
# The one for the name of a new file has a line to type it in:
#
#   Save Untitled
#
#   File name
#   src/new.c|
#
#
#         Save      Cancel
#
# Cancel goes back to the dialog that was there before.
#
# The one for deleting has the name of the file or directory, for a directory
# also what is lost with it, and the buttons Delete and Cancel.
#
# The one for a new session is the one for a name of a file, with the label
# "Session name (also its git branch)" and the buttons Create and Cancel.
#
# It only asks.  The answer goes to the function that opened it, avim#CloseTab(),
# avim#Quit(), avim#SaveNew(), avim#DeleteFile(), avim#UndoChange() or
# avim#session#Create().  See ":help avim-close-tab", ":help avim-quit",
# ":help avim-new-file", ":help avim-delete-file", ":help avim-undo-change" and
# ":help :newsession".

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
const NAME_BUTTONS = [
  [' Save ', 'save'],
  [' Cancel ', ''],
]
const SESSION_BUTTONS = [
  [' Create ', 'create'],
  [' Cancel ', ''],
]
const DELETE_BUTTONS = [
  [' Delete ', 'delete'],
  [' Cancel ', ''],
]
const GAP = '    '
const QUESTION = 'You have unsaved changes. Keep them?'
const WIDTH = 36
# The dialog for a name is wider, for a path.
const NAME_WIDTH = 60

var dialog = 0
var shadow = 0
var focus = 0
var title = ''
var buttons: list<list<string>> = []
var rows = 0
# The names of the files the question is about, empty for Yes and No.
var files: list<string> = []
# What is asked about them, empty when the title says it.
var question = ''
# More lines above the buttons.
var notes: list<string> = []
# The function call for the answer, with "%s" where the answer goes.
var callback = ''
var saved_t_ve = ''
var cursor_hidden = false
var width = WIDTH
# The dialog for a name: what is typed, where the cursor is in it, what was
# wrong with the last answer and the name that <CR> replaces the file of.
var naming = false
var path = ''
var pcol = 0
var error = ''
var replace = ''
var replacing = false
var back = ''
# The line above the name, and what an empty one is told.
var label = ''
var wanted = ''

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

# The name that was typed.
export def Path(): string
  return path
enddef

# The answer is to replace the file that is there.
export def Replace(): bool
  return replacing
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

# Run "cmd" after the filter returned.  Without one, only close.
def Later(cmd: string)
  Close()
  if cmd != ''
    feedkeys("\<Cmd>call " .. cmd .. "\<CR>", 'in')
  endif
enddef

# Save in the dialog for a name.
def AcceptName()
  var typed = trim(path)
  if typed == ''
    error = wanted
    focus = 0
    return
  endif
  replacing = typed == replace
  path = typed
  Later(callback)
enddef

# "focus" is 0 for the line with the name, then one for each button.
def NameKey(key: string)
  var before = strcharpart(path, 0, pcol)
  var after = strcharpart(path, pcol)
  var c = char2nr(key)
  # CTRL-C does not get here, Vim closes the popup.
  if key == "\<Esc>"
    Later(back)
    return
  elseif key == "\<Tab>" || key == "\<Down>"
    focus = (focus + 1) % (len(buttons) + 1)
  elseif key == "\<S-Tab>" || key == "\<Up>"
    focus = (focus + len(buttons)) % (len(buttons) + 1)
  elseif key == "\<CR>" || key == "\<NL>" || (key == ' ' && focus > 0)
    if focus > 0 && buttons[focus - 1][1] == ''
      Later(back)
      return
    endif
    AcceptName()
  elseif focus > 0
    # On the buttons, the keys do not change the name.
    if key == "\<Left>" || key == "\<Right>"
      focus = focus == 1 ? 2 : 1
    endif
  elseif key == "\<BS>" || key == "\<C-H>" || key == "\x7f"
    if pcol > 0
      path = strcharpart(before, 0, pcol - 1) .. after
      pcol -= 1
      error = ''
    endif
  elseif key == "\<Del>"
    path = before .. strcharpart(after, 1)
    error = ''
  elseif key == "\<Left>"
    pcol = max([0, pcol - 1])
  elseif key == "\<Right>"
    pcol = min([strchars(path), pcol + 1])
  elseif key == "\<Home>" || key == "\<C-A>"
    pcol = 0
  elseif key == "\<End>" || key == "\<C-E>"
    pcol = strchars(path)
  elseif key == "\<C-U>"
    path = after
    pcol = 0
    error = ''
  elseif c >= 32 && c != 127 && (c < 128 || c >= 160)
    var text = substitute(key, '[[:cntrl:]]', '', 'g')
    path = before .. text .. after
    pcol += strchars(text)
    error = ''
  endif
  Render()
enddef

def Filter(id: number, key: string): bool
  if naming
    NameKey(key)
    return true
  endif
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

# The dialog for a name.
def RenderName()
  # Show the end of a name that does not fit, up to the cursor.
  var from = 0
  while strdisplaywidth(strcharpart(path, from, pcol - from)) > width - 1
    from += 1
  endwhile
  var shown = strcharpart(path, from)
  while strdisplaywidth(shown) > width
    shown = strcharpart(shown, 0, strchars(shown) - 1)
  endwhile
  var line = shown .. repeat(' ', width - strdisplaywidth(shown))
  var input: list<dict<any>> = [
    {col: 1, length: strlen(line), type: 'AvimDlgInput'},
  ]
  if focus == 0
    add(input, {col: byteidx(line, pcol - from) + 1,
          length: strlen(strcharpart(line, pcol - from, 1)),
          type: 'AvimDlgCursor'})
  endif
  popup_settext(dialog, [
    {text: title, props: [{col: 1, length: strlen(title), type: 'AvimDlgTitle'}]},
    {text: '', props: []},
    {text: label, props: [{col: 1, length: strlen(label), type: 'AvimDlgLabel'}]},
    {text: line, props: input},
    {text: error, props: [{col: 1, length: strlen(error), type: 'AvimDlgErr'}]},
    {text: '', props: []},
    ButtonRow(focus - 1),
  ])
enddef

# The buttons in the middle of the line, "lit" is the one with the focus.
def ButtonRow(lit: number): dict<any>
  var used = strlen(join(mapnew(buttons, (_, b) => b[0]), GAP))
  var line = repeat(' ', (width - used) / 2)
  var props: list<dict<any>> = []
  for i in range(len(buttons))
    var button = buttons[i][0]
    add(props, {col: strlen(line) + 1, length: strlen(button),
          type: i == lit ? 'AvimDlgBtnFocus' : 'AvimDlgBtn'})
    line ..= button .. GAP
  endfor
  return {text: line, props: props}
enddef

def Render()
  if naming
    RenderName()
    return
  endif
  var name = join(files, ', ')
  if len(files) > 1 && strdisplaywidth(name) > WIDTH
    name = len(files) .. ' files'
  elseif question == '' && strdisplaywidth(name) > WIDTH
    # The end of a long name tells more than the start.
    while strdisplaywidth(name) > WIDTH - 3
      name = strcharpart(name, 1)
    endwhile
    name = '...' .. name
  endif
  var text: list<dict<any>> = [
    {text: title, props: [{col: 1, length: strlen(title), type: 'AvimDlgTitle'}]},
    {text: '', props: []},
  ]
  if !empty(files)
    text += [
      {text: name, props: [{col: 1, length: strlen(name), type: 'AvimDlgDim'}]},
      {text: '', props: []},
    ]
  endif
  if question != ''
    text += [
      {text: question, props: []},
      {text: '', props: []},
    ]
  endif
  if !empty(notes)
    text += mapnew(notes, (_, l) => ({text: l, props: []})) + [{text: '', props: []}]
  endif
  popup_settext(dialog, text + [ButtonRow(focus)])
enddef

def Place()
  if naming
    width = max([1, min([NAME_WIDTH, &columns - 6])])
    popup_setoptions(dialog, {minwidth: width, maxwidth: width})
    Render()
  endif
  var outer_w = width + 4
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
  highlight default AvimDlgLabel ctermfg=250 guifg=#abb2bf cterm=bold gui=bold
  highlight default AvimDlgErr ctermfg=204 guifg=#e06c75 cterm=bold gui=bold
  highlight default AvimDlgInput ctermbg=238 guibg=#2c313a
  avim#colors#DefineDialog()
  for type in ['AvimDlgTitle', 'AvimDlgDim', 'AvimDlgBtn', 'AvimDlgBtnFocus',
      'AvimDlgLabel', 'AvimDlgErr', 'AvimDlgInput']
    if empty(prop_type_get(type))
      prop_type_add(type, {highlight: type})
    endif
  endfor
  # Over the box it is typed in.
  if empty(prop_type_get('AvimDlgCursor'))
    prop_type_add('AvimDlgCursor', {highlight: 'AvimDlgCursor', priority: 100})
  endif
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
# "warn" has lines about what else is lost: then <CR> alone does not do it.
export def Open(heading: string, names: list<string>, call: string,
    warn: list<string> = []): bool
  if IsOpen()
    return true
  endif
  var height = (empty(names) ? 3 : 7) + (empty(warn) ? 0 : len(warn) + 1)
  if &columns < WIDTH + 6 || &lines < height + 5
    return false
  endif
  naming = false
  files = names
  question = empty(names) ? '' : QUESTION
  buttons = empty(names) ? CONFIRM_BUTTONS : UNSAVED_BUTTONS
  notes = warn
  focus = empty(warn) ? 0 : len(buttons) - 1
  width = WIDTH
  return Create(heading, height, call)
enddef

# Ask before the file "name" is deleted.  "call" is what to call when the answer
# is Delete.  Cancel has the focus, so that <CR> alone does not delete.  For a
# directory "heading" says that it is one and "warn" has lines about what is
# lost.  Return FALSE when the screen is too small for the dialog.
export def OpenDelete(name: string, call: string,
    heading: string = 'This file is about to be deleted',
    warn: list<string> = []): bool
  if IsOpen()
    return true
  endif
  var height = 5 + (empty(warn) ? 0 : len(warn) + 1)
  if &columns < WIDTH + 6 || &lines < height + 5
    return false
  endif
  naming = false
  files = [name]
  question = ''
  notes = warn
  buttons = DELETE_BUTTONS
  focus = 1
  width = WIDTH
  return Create(heading, height, call)
enddef

# Ask for the name of a new file.  "call" is what to call when there is an
# answer, Path() has it, and "cancel" what to call to go back.  "text" is what
# is in the line at first, "message" what was wrong with it, and "may_replace"
# the name that <CR> replaces the file of.  Return FALSE when the screen is too
# small for the dialog.
export def OpenName(heading: string, call: string, cancel: string,
    text: string, message: string, may_replace: string): bool
  if IsOpen()
    return true
  endif
  label = 'File name'
  wanted = 'Type a file name.'
  buttons = NAME_BUTTONS
  return OpenLine(heading, call, cancel, text, message, may_replace)
enddef

# Ask for the name of a new session, which is also its git branch.  The
# arguments are the ones of OpenName().  Cancel only closes the dialog.
export def OpenSession(call: string, text: string, message: string): bool
  if IsOpen()
    return true
  endif
  label = 'Session name (also its git branch)'
  wanted = 'Type a session name.'
  buttons = SESSION_BUTTONS
  return OpenLine('New session', call, '', text, message, '')
enddef

# The dialog with a line to type a name in.
def OpenLine(heading: string, call: string, cancel: string, text: string,
    message: string, may_replace: string): bool
  if &columns < WIDTH + 6 || &lines < 12
    return false
  endif
  naming = true
  path = text
  pcol = strchars(text)
  error = message
  replace = may_replace
  replacing = false
  back = cancel
  focus = 0
  width = WIDTH
  return Create(heading, 7, call)
enddef

def Create(heading: string, height: number, call: string): bool
  SetupHighlight()
  title = heading
  callback = call
  rows = height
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
