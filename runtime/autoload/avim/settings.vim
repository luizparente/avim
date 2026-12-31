vim9script

# aVim: the Settings dialog, and the lines in ~/.avimrc that it changes
#
# Maintainer:	Luiz Parente
# Last Change:	2026 Dec 31
#
# A modal dialog in the middle of the screen with a drop shadow, the same shape
# as the Commit Dialog:
#
#   Settings
#
#   Defaults  used at startup
#
#   Harness
#     [ ] Claude
#     [ ] Copilot
#     [x] Other    claude --continue|
#
#   Explorer
#     [x] Diff Explorer
#     [ ] File Explorer
#
#   Terminal visibility
#     [x] Visible
#     [ ] Hidden
#
#   Saved in ~/.avimrc, used when aVim starts.
#                   Close
#
# Zero or one harness is selected, and always exactly one of the other two.  A
# change is written to ~/.avimrc right away, there is no button to save.
#
# See ":help avim-settings".

# The settings: the variable, what it is when it is not set, and what it can be.
# Any command can be the harness, '' asks for one.
const SETTINGS = {
  harness: {name: 'avim_harness', default: '', allowed: []},
  explorer: {name: 'avim_explorer', default: 'diff', allowed: ['diff', 'files']},
  terminal: {name: 'avim_terminal', default: 'visible', allowed: ['visible', 'hidden']},
}
const GROUPS = ['harness', 'explorer', 'terminal']
const LABELS = {
  harness: 'Harness',
  explorer: 'Explorer',
  terminal: 'Terminal visibility',
}

# Text property types, and their highlight groups.
const PROP_TYPES = [
  'AvimDlgTitle', 'AvimDlgLabel', 'AvimDlgLabelFocus', 'AvimDlgBox',
  'AvimDlgDim', 'AvimDlgErr', 'AvimDlgInput', 'AvimDlgBtn', 'AvimDlgBtnFocus',
]
# Text property types that are drawn over the others.
const TOP_TYPES = ['AvimDlgSel', 'AvimDlgCursor']

const INFO = 'Saved in ~/.avimrc, used when aVim starts.'
# Cells before the line to type a command in: the check box and "Other".
const FIELD_COL = 13

# The popup windows: the dialog and the shadow behind it.  Zero when closed.
var dialog = 0
var shadow = 0
var saved_t_ve = ''
var cursor_hidden = false
var cw = 0

# The check boxes, in the order they are shown: "group", "label" and the "value"
# of the setting.  The one for another harness has an empty value.
var items: list<dict<string>> = []
# What is selected: the value of each setting.
var values: dict<string> = {}
# What has the focus: an index in "items", or one of these.
const FIELD = 100
const BUTTON = 101
var focus = 0
# The command of the other harness, as it is typed, the cursor in it (a
# character index), and the last one that was accepted.
var text = ''
var tcol = 0
var command = ''
# The line above the button.
var status = ''
var status_error = false
# The item (or FIELD or BUTTON) in each line of the dialog, for the mouse.
var line_items: list<number> = []

# Settings {{{1

def Valid(setting: string, value: any): bool
  return type(value) == v:t_string
        && (empty(SETTINGS[setting].allowed) || index(SETTINGS[setting].allowed, value) >= 0)
enddef

# The value of a setting, the default when it is not set or not right.
export def Value(setting: string): string
  var value: any = get(g:, SETTINGS[setting].name, '')
  return Valid(setting, value) ? value : SETTINGS[setting].default
enddef

# The name of the settings file.  Vim also reads the one that starts with "_".
export def File(): string
  var path = expand('~/.avimrc')
  var other = expand('~/_avimrc')
  return getftype(path) == '' && getftype(other) != '' ? other : path
enddef

# An assignment of a setting, and one that can be changed: a string, or the
# get() of the template, that is not indented (that may be in an ":if") and that
# does not go on in the next line.
def AnyPattern(setting: string): string
  var name = 'g:' .. SETTINGS[setting].name
  return '^[ \t:]*\%(unlet!\=\s\+' .. name .. '\>\|\%(let\s\+\)\=' .. name .. '\s*\.\{,2}=\)'
enddef

def OwnPattern(setting: string): string
  return '^\%(let\s\+\)\=g:' .. SETTINGS[setting].name .. '\s*=\s*\zs'
        .. '\%(''\%([^'']\|''''\)*''\|"[^"\\]*"\|get(g:,[^()]*)\)'
        .. '\ze\s*\%(["#].*\)\=\r\=$'
enddef

# The index of the line that decides what "setting" is, -1 when it is not there
# or when it is a line that must be left alone.
def FindLine(lines: list<string>, setting: string): number
  var found = -1
  for i in range(len(lines))
    if lines[i] =~ AnyPattern(setting)
      found = i
    endif
  endfor
  if found < 0 || lines[found] !~ OwnPattern(setting)
        || get(lines, found + 1, '') =~ '^\s*\\'
    return -1
  endif
  return found
enddef

# Change "setting" in the lines of the file, as readfile() with "b" gives them.
# Only its own line is changed.  Without one that can be changed it is added at
# the end, so that it is used and not what an earlier line has.
export def SetLine(from: list<string>, setting: string, value: string): list<string>
  var lines = copy(from)
  var literal = "'" .. substitute(value, "'", "''", 'g') .. "'"
  var at = FindLine(lines, setting)
  if at >= 0
    var [_, start, end] = matchstrpos(lines[at], OwnPattern(setting))
    lines[at] = strpart(lines[at], 0, start) .. literal .. strpart(lines[at], end)
    return lines
  endif

  var cr = get(lines, 0, '') =~ '\r$' ? "\r" : ''
  var vim9 = indexof(lines, (_, l) => l =~ '^\s*vim9s\%[cript]\>') >= 0
  var new = [(vim9 ? '# ' : '" ') .. 'Changed with :settings' .. cr,
        (vim9 ? '' : 'let ') .. 'g:' .. SETTINGS[setting].name .. ' = ' .. literal .. cr]
  # The last item is empty when the file ends in a line break.
  if !empty(lines) && lines[-1] == ''
    remove(lines, -1)
  elseif !empty(lines)
    lines[-1] ..= cr
  endif
  # What comes after ":finish" is not used.
  var stop = indexof(lines, (_, l) => l =~ '^finish\>')
  extend(lines, new, stop < 0 ? len(lines) : stop)
  return add(lines, '')
enddef

# What the file sets "setting" to, "fallback" when that cannot be told.
def FileValue(lines: list<string>, setting: string, fallback: string): string
  var at = FindLine(lines, setting)
  var value = at < 0 ? '' : matchstr(lines[at], OwnPattern(setting))
  if value !~ '^[''"]'
    return fallback
  endif
  value = value[0] == "'" ? substitute(value[1 : -2], "''", "'", 'g') : value[1 : -2]
  return Valid(setting, value) ? value : fallback
enddef

def ReadFile(): list<string>
  return readfile(File(), 'b')
enddef

# Write the file, all of it or nothing.  A symlink stays a symlink.
def WriteFile(lines: list<string>)
  var path = resolve(File())
  var temp = path .. '.tmp' .. getpid()
  try
    if writefile(lines, temp, 'bs') == 0
          && (getftype(path) == '' || setfperm(temp, getfperm(path)) != 0)
          && rename(temp, path) == 0
      return
    endif
  catch
    # No permission to make a file there, but maybe to write this one.
  endtry
  silent! delete(temp)
  if writefile(lines, path, 'bs') != 0
    throw 'aVim: cannot write ' .. path
  endif
enddef

# The vimrc that is used while there is no ~/.avimrc, as a line for ":source",
# '' for none.  In the order in which main.c looks for them.  avimrc_base() in
# scripts/lib/common.sh and Get-AvimrcBase in common.ps1 do the same.
def OldVimrc(): string
  var names: list<string> = has('win32')
        ? ['~/_vimrc', '~/.vimrc', '~/vimfiles/vimrc', '$VIM/_vimrc', '$VIM/.vimrc',
           '~/_exrc', '~/.exrc', '$VIM/_exrc', '$VIM/.exrc']
        : ['~/.vimrc', '~/_vimrc', '~/.vim/vimrc',
           empty($XDG_CONFIG_HOME) ? '~/.config/vim/vimrc' : '$XDG_CONFIG_HOME/vim/vimrc',
           '~/.exrc', '~/_exrc']
  for name in names
    if filereadable(expand(name))
      return name
    endif
  endfor
  return ''
enddef

# Make ~/.avimrc, with the defaults, when it is not there.  It loads the vimrc
# that was used until now, or the defaults of Vim, so that nothing changes.
export def Create()
  if getftype(File()) != ''
    return
  endif
  var old = OldVimrc()
  var base = old == ''
        ? ['" The defaults of Vim: syntax highlighting, file types and more.',
           'source $VIMRUNTIME/defaults.vim']
        : ['" Your settings for Vim.  Remove these lines to not use them in aVim.',
           "if filereadable(expand('" .. old .. "'))", '  source ' .. old, 'endif']
  var lines: list<string> = []
  for line in readfile($VIMRUNTIME .. '/avimrc_template.vim')
    if line == '@BASE@'
      extend(lines, base)
    else
      add(lines, line)
    endif
  endfor
  WriteFile(add(lines, ''))
enddef

# Called when aVim starts.  Not when it was told to use another file.  It is
# not a problem when the file cannot be made.
export def Start()
  if indexof(v:argv, (_, a) => a =~ '^-[A-Za-z]*u$' || a == '--clean') > 0
    return
  endif
  try
    Create()
  catch
  endtry
enddef

# Store "value" in ~/.avimrc.  Return FALSE and tell why when that fails, then
# the setting stays what it was.
def Store(setting: string, value: string): bool
  try
    Create()
    WriteFile(SetLine(ReadFile(), setting, value))
  catch
    status = 'Cannot write ' .. fnamemodify(File(), ':~') .. '.'
    status_error = true
    return false
  endtry
  values[setting] = value
  g:[SETTINGS[setting].name] = value
  # When the file is open, show what is in it now.
  for info in getbufinfo(File())
    if info.loaded && !info.changed
      var save = getbufvar(info.bufnr, '&autoread')
      setbufvar(info.bufnr, '&autoread', true)
      execute 'silent! checktime ' .. info.bufnr
      setbufvar(info.bufnr, '&autoread', save)
    endif
  endfor
  return true
enddef

# The dialog {{{1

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

# The window IDs of the dialog and its shadow, zero when it is closed.
export def Popup(): number
  return dialog
enddef

export def Shadow(): number
  return shadow
enddef

export def Close()
  if dialog != 0
    popup_close(dialog)
  endif
enddef

# Also called when Vim closed the popup, for CTRL-C.
def OnClose(id: number, _result: any)
  dialog = 0
  if focus == FIELD
    LeaveField()
  endif
  if shadow != 0
    popup_close(shadow)
    shadow = 0
  endif
  autocmd! avim_settings
  ShowCursor()
enddef

export def Open()
  if IsOpen()
    return
  endif
  if &columns < 40 || &lines < 18
    echohl ErrorMsg
    echomsg 'aVim: the window is too small for the settings dialog'
    echohl None
    return
  endif
  items = []
  for h in avim#HARNESSES
    add(items, {group: 'harness', label: h.label, value: h.cmd})
  endfor
  items += [
    {group: 'explorer', label: 'Diff Explorer', value: 'diff'},
    {group: 'explorer', label: 'File Explorer', value: 'files'},
    {group: 'terminal', label: 'Visible', value: 'visible'},
    {group: 'terminal', label: 'Hidden', value: 'hidden'},
  ]
  # Another aVim may have changed the file after this one started.
  var lines: list<string> = []
  try
    lines = ReadFile()
  catch
  endtry
  for group in GROUPS
    values[group] = FileValue(lines, group, Value(group))
  endfor
  command = OtherOn() ? values.harness : ''
  text = command
  tcol = strchars(text)
  focus = GroupItem('harness')
  Inform()

  SetupHighlight()
  HideCursor()
  dialog = popup_create([''], {
    zindex: 300,
    pos: 'topleft',
    line: 1,
    col: 1,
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
    callback: OnClose,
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
  augroup avim_settings
    autocmd!
    autocmd VimResized * Place()
  augroup END
  Place()
enddef

def SetupHighlight()
  highlight default AvimDlgNormal ctermfg=252 ctermbg=235 guifg=#abb2bf guibg=#1e2127
  highlight default AvimDlgShadow ctermfg=NONE ctermbg=232 guifg=NONE guibg=#050505
  highlight default AvimDlgLabel ctermfg=250 guifg=#abb2bf cterm=bold gui=bold
  highlight default AvimDlgDim ctermfg=244 guifg=#7f848e
  highlight default AvimDlgErr ctermfg=204 guifg=#e06c75 cterm=bold gui=bold
  highlight default AvimDlgInput ctermbg=238 guibg=#2c313a
  avim#colors#DefineDialog()
  for type in PROP_TYPES
    if empty(prop_type_get(type))
      prop_type_add(type, {highlight: type})
    endif
  endfor
  for type in TOP_TYPES
    if empty(prop_type_get(type))
      prop_type_add(type, {highlight: type, priority: 100})
    endif
  endfor
enddef

# Work out the size, draw, and put the dialog in the middle of the screen, the
# shadow one line and two columns off.
def Place()
  if !IsOpen()
    return
  endif
  cw = max([min([&columns - 12, 56]), 28])
  Render()
  var rows = len(line_items)
  var line = max([1, (&lines - rows - 2) / 2 + 1])
  var col = max([1, (&columns - cw - 4) / 2 + 1])
  popup_setoptions(dialog, {
    line: line,
    col: col,
    minwidth: cw,
    maxwidth: cw,
    minheight: rows,
    maxheight: rows,
  })
  popup_setoptions(shadow, {
    line: line + 1,
    col: col + 2,
    minwidth: cw + 4,
    maxwidth: cw + 4,
    minheight: rows + 2,
    maxheight: rows + 2,
  })
enddef

# Drawing {{{1

# The other harness, for which a command is typed.
def OtherItem(): number
  return indexof(items, (_, i) => i.group == 'harness' && i.value == '')
enddef

def OtherOn(): bool
  return focus == FIELD || (values.harness != ''
        && indexof(items, (_, i) => i.group == 'harness' && i.value == values.harness) < 0)
enddef

def IsOn(idx: number): bool
  if idx == OtherItem()
    return OtherOn()
  endif
  # While the command of the other one is typed that one is selected.
  return items[idx].value == values[items[idx].group]
        && !(items[idx].group == 'harness' && focus == FIELD)
enddef

# The selected item of a group, or its first one.
def GroupItem(group: string): number
  for i in range(len(items))
    if items[i].group == group && IsOn(i)
      return i
    endif
  endfor
  return indexof(items, (_, i) => i.group == group)
enddef

# Make a line of text with text properties from [text, property type] pairs.
def Build(segs: list<list<string>>): dict<any>
  var line = ''
  var props: list<dict<any>> = []
  for [t, type] in segs
    if type != '' && t != ''
      add(props, {col: strlen(line) + 1, length: strlen(t), type: type})
    endif
    line ..= t
  endfor
  return {text: line, props: props}
enddef

def PadTo(s: string, w: number): string
  return s .. repeat(' ', w - strdisplaywidth(s))
enddef

# The start of "s" that fits in "w" cells.
def Clip(s: string, w: number): string
  var shown = s
  while strdisplaywidth(shown) > w
    shown = strcharpart(shown, 0, strchars(shown) - 1)
  endwhile
  return shown
enddef

def ItemRow(idx: number): dict<any>
  var other = idx == OtherItem()
  var width = other ? FIELD_COL - 3 : cw - 2
  var row = Build([['  ', ''], [IsOn(idx) ? '[x]' : '[ ]', 'AvimDlgBox'],
        [PadTo(' ' .. items[idx].label, width - 3), ''], [other ? ' ' : '', '']])
  if focus == idx
    add(row.props, {col: 3, length: strlen(row.text) - (other ? 3 : 2), type: 'AvimDlgSel'})
  endif
  if other
    AddField(row)
  endif
  return row
enddef

# The line to type a command in, behind the check box.
def AddField(row: dict<any>)
  var width = cw - FIELD_COL
  # Of a command that does not fit the start is shown.  While it is typed that
  # is the end, up to the cursor.
  var from = 0
  while focus == FIELD
      && strdisplaywidth(strcharpart(text, from, tcol - from)) > width - 1
    from += 1
  endwhile
  var hint = text == '' && focus != FIELD
  var line = PadTo(Clip(hint ? 'command to start' : strcharpart(text, from), width), width)
  row.text = PadTo(row.text, FIELD_COL)
  var start = strlen(row.text)
  add(row.props, {col: start + 1, length: strlen(line), type: 'AvimDlgInput'})
  if hint || !OtherOn()
    add(row.props, {col: start + 1, length: strlen(line), type: 'AvimDlgDim'})
  endif
  if focus == FIELD
    var at = tcol - from
    add(row.props, {col: start + byteidx(line, at) + 1,
          length: strlen(strcharpart(line, at, 1)), type: 'AvimDlgCursor'})
  endif
  row.text ..= line
enddef

# The text above the button when there is nothing else to tell.
def Inform()
  status = !empty($AVIMINIT) ? '$AVIMINIT is set, so ~/.avimrc is not used.'
        : !empty($VIMINIT) ? '$VIMINIT is set, so ~/.avimrc is not used.'
        : INFO
  status_error = false
enddef

def Render()
  var rows: list<dict<any>> = []
  line_items = []
  # Without the empty lines it fits in a small window.
  var blanks = &lines >= 24
  var Add = (row: dict<any>, item: number) => {
    add(rows, row)
    add(line_items, item)
  }
  var Blank = () => {
    if blanks
      Add(Build([]), -1)
    endif
  }

  Add(Build([['Settings', 'AvimDlgTitle']]), -1)
  Blank()
  Add(Build([['Defaults', 'AvimDlgLabel'], ['  used at startup', 'AvimDlgDim']]), -1)
  for group in GROUPS
    Blank()
    var focused = focus == FIELD ? group == 'harness'
          : focus < FIELD && items[focus].group == group
    Add(Build([[LABELS[group], focused ? 'AvimDlgLabelFocus' : 'AvimDlgLabel']]), -1)
    for i in range(len(items))
      if items[i].group == group
        Add(ItemRow(i), i)
      endif
    endfor
  endfor
  Blank()
  Add(Build([[Clip(status, cw), status_error ? 'AvimDlgErr' : 'AvimDlgDim']]), -1)
  var button = ' Close '
  Add(Build([[repeat(' ', (cw - strlen(button)) / 2), ''],
        [button, focus == BUTTON ? 'AvimDlgBtnFocus' : 'AvimDlgBtn']]), BUTTON)
  popup_settext(dialog, rows)
enddef

# Keys {{{1

def EnterField()
  focus = FIELD
  tcol = strchars(text)
enddef

# The line with the command loses the focus: what is in it is stored.  An empty
# one is not a command, then what was selected before comes back.
def LeaveField()
  focus = OtherItem()
  var typed = trim(text)
  if typed != '' && (typed == values.harness || Store('harness', typed))
    command = OtherOn() ? typed : ''
  endif
  text = command
  tcol = strchars(text)
enddef

# Select the check box "idx", or for a harness also unselect it.
def Toggle(idx: number)
  var item = items[idx]
  var on = IsOn(idx)
  if item.group != 'harness'
    if on
      status = 'One of these two is always selected.'
    else
      Store(item.group, item.value)
    endif
  elseif on
    Store('harness', '')
  elseif idx == OtherItem()
    if text != ''
      Store('harness', text)
    endif
    if !status_error
      EnterField()
    endif
  elseif Store('harness', item.value) && !executable(item.value)
    status = item.value .. ' was not found in $PATH.'
    status_error = true
  endif
enddef

# <Tab>: to the next or previous group, the line with the command and the button
# included.
def NextGroup(step: number)
  var stops: list<number> = []
  for group in GROUPS
    add(stops, GroupItem(group))
    if group == 'harness' && OtherOn()
      add(stops, FIELD)
    endif
  endfor
  add(stops, BUTTON)
  var now = focus >= FIELD ? index(stops, focus) : index(stops, GroupItem(items[focus].group))
  if focus == FIELD
    LeaveField()
  endif
  # When the command was not accepted there is no line with one to go to, and
  # the group before it is the one of the harness.
  var to = stops[(now + step + len(stops)) % len(stops)]
  if to == FIELD
    EnterField()
  else
    focus = to
  endif
enddef

# To the next or previous line.
def Move(step: number)
  if focus == FIELD
    LeaveField()
  endif
  var at = focus == BUTTON ? len(items) : focus
  at = (at + step + len(items) + 1) % (len(items) + 1)
  focus = at == len(items) ? BUTTON : at
enddef

def FieldKey(key: string)
  var before = strcharpart(text, 0, tcol)
  var after = strcharpart(text, tcol)
  var c = char2nr(key)
  if key == "\<CR>" || key == "\<NL>"
    if trim(text) == ''
      status = 'Type the command to start.'
      status_error = true
    else
      LeaveField()
    endif
  elseif key == "\<BS>" || key == "\<C-H>" || key == "\x7f"
    if tcol > 0
      text = strcharpart(before, 0, tcol - 1) .. after
      tcol -= 1
    endif
  elseif key == "\<Del>"
    text = before .. strcharpart(after, 1)
  elseif key == "\<Left>"
    tcol = max([0, tcol - 1])
  elseif key == "\<Right>"
    tcol = min([strchars(text), tcol + 1])
  elseif key == "\<Home>" || key == "\<C-A>"
    tcol = 0
  elseif key == "\<End>" || key == "\<C-E>"
    tcol = strchars(text)
  elseif key == "\<C-U>"
    text = after
    tcol = 0
  elseif c >= 32 && c != 127 && (c < 128 || c >= 160)
    var typed = substitute(key, '[[:cntrl:]]', '', 'g')
    text = before .. typed .. after
    tcol += strchars(typed)
  endif
enddef

# A click on a check box, on the line with the command or on the button.
def Click()
  var pos = getmousepos()
  if pos.winid != dialog || pos.line < 1 || pos.line > len(line_items)
    return
  endif
  var item = line_items[pos.line - 1]
  # The border and the padding are before the text.
  var in_field = item == OtherItem() && pos.wincol - 2 > FIELD_COL
  if item < 0 || (in_field && focus == FIELD)
    return
  endif
  if focus == FIELD
    LeaveField()
  endif
  if item == BUTTON
    Close()
    return
  endif
  focus = item
  if in_field && OtherOn()
    EnterField()
  else
    Toggle(item)
  endif
enddef

def Filter(id: number, key: string): bool
  # Not a key that was typed, such as <CursorHold>: the message stays.
  if key != "\<LeftMouse>" && key[0 : 1] == "\x80\xfd"
    return true
  endif
  Inform()
  if key == "\<LeftMouse>"
    Click()
  elseif key == "\<Esc>" && focus == FIELD
    LeaveField()
  elseif key == "\<Esc>" || key == "\<C-C>"
    Close()
  elseif key == "\<Tab>"
    NextGroup(1)
  elseif key == "\<S-Tab>"
    NextGroup(-1)
  elseif key == "\<Down>"
    Move(1)
  elseif key == "\<Up>"
    Move(-1)
  elseif focus == FIELD
    FieldKey(key)
  elseif key == 'j' || key == "\<C-N>"
    Move(1)
  elseif key == 'k' || key == "\<C-P>"
    Move(-1)
  elseif key == ' ' || key == "\<CR>" || key == "\<NL>" || (key == 'x' && focus != BUTTON)
    if focus == BUTTON
      Close()
    else
      Toggle(focus)
    endif
  elseif (key == "\<Right>" || key == 'l' || key == 'i') && focus == OtherItem() && OtherOn()
    EnterField()
  endif
  if IsOpen()
    Render()
  endif
  return true
enddef

# vim: sw=2 sts=2 et
