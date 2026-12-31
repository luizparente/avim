vim9script

# aVim: quitting all of aVim when it has several sessions, and the dialog that
# lists sessions for that and for the ones left on disk.
#
# Maintainer:	Luiz Parente
# Last Change:	2026 Dec 30
#
# The parent knows every session and asks git what removing a worktree would
# lose.  This script shows that and sends the answer back.  It also does what
# the parent asks of this session: say what is not written, write it, leave.
# See ":help avim-quit-all".

const WIDTH = 46
const LIST_ROWS = 8

# --- the dialog -----------------------------------------------------------

var dialog = 0
var shadow = 0
var spec: dict<any> = {}
var checked = true
var focus = 0
var scroll = 0
var shown_rows = 0
var width = WIDTH
# No empty lines, when the window is too low for them.
var tight = false
var saved_t_ve = ''
var cursor_hidden = false

export def IsOpen(): bool
  return dialog != 0 && !empty(popup_getpos(dialog))
enddef

export def Popup(): number
  return dialog
enddef

# What the open dialog is about, '' when there is none.
export def Kind(): string
  return IsOpen() ? spec.kind : ''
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

# Close without an answer.
export def Close()
  var id = dialog
  dialog = 0
  if shadow != 0
    popup_close(shadow)
    shadow = 0
  endif
  if id != 0
    popup_close(id)
    ShowCursor()
  endif
enddef

# Something else closed the popup, such as CTRL-C: that is Cancel.
def OnClose(id: number, _result: any)
  if id != dialog
    return
  endif
  var Done = spec.Done
  var state = checked
  Close()
  Done('', state)
enddef

def Answer(what: string)
  var Done = spec.Done
  var state = checked
  Close()
  Done(what, state)
enddef

# Break "text" into lines of at most "room" cells.
def Wrap(text: string, room: number): list<string>
  var out: list<string> = []
  var line = ''
  for word in split(text)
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

export def Clip(text: string, room: number): string
  if strdisplaywidth(text) <= room
    return text
  endif
  var cut = text
  while cut != '' && strdisplaywidth(cut) > room - 3
    cut = strcharpart(cut, 0, strchars(cut) - 1)
  endwhile
  return cut .. '...'
enddef

def HasCheck(): bool
  return spec.check != ''
enddef

# The number of things the focus can be on.
def Stops(): number
  return len(spec.buttons) + (HasCheck() ? 1 : 0)
enddef

# The width of the buttons without the space between them.
def ButtonsWidth(): number
  return reduce(spec.buttons, (n, b) => n + strdisplaywidth(b[0]), 0)
enddef

# The lines of the dialog.  "room" is how many of the list are shown.
def Build(room: number): list<dict<any>>
  var out: list<dict<any>> = []
  var Add = (text: string, type: string) => {
    if text != '' || !tight
      add(out, {text: text, props: type == '' || text == '' ? []
            : [{col: 1, length: strlen(text), type: type}]})
    endif
  }
  Add(Clip(spec.title, width), 'AvimDlgTitle')
  Add('', '')
  for text in spec.lead
    for line in Wrap(text, width)
      Add(line, '')
    endfor
  endfor
  if HasCheck()
    Add('', '')
    var label = Wrap(spec.check, width - 4)
    Add((checked ? '[x] ' : '[ ] ') .. label[0], focus == 0 ? 'AvimDlgBtnFocus' : '')
    for line in label[1 :]
      Add('    ' .. line, focus == 0 ? 'AvimDlgBtnFocus' : '')
    endfor
  endif
  var body: dict<any> = spec.Body(checked)
  if !empty(body.head)
    Add('', '')
    for text in body.head
      for line in Wrap(text, width)
        Add(line, 'AvimDlgDim')
      endfor
    endfor
  endif
  var items: list<string> = body.items
  if !empty(items)
    var n = min([room, len(items)])
    scroll = max([0, min([scroll, len(items) - n])])
    for i in range(n)
      Add(Clip(items[scroll + i], width), '')
    endfor
    if len(items) > n
      Add(printf('%d-%d of %d   j/k scroll', scroll + 1, scroll + n, len(items)),
            'AvimDlgDim')
    endif
  endif
  Add('', '')
  # Closer together in a narrow window.
  var between = len(spec.buttons) - 1
  var gap = between == 0 ? 0
        : max([0, min([2, (width - ButtonsWidth()) / between])])
  var total = ButtonsWidth() + gap * between
  var line = repeat(' ', max([0, (width - total) / 2]))
  var props: list<dict<any>> = []
  var first = HasCheck() ? 1 : 0
  for i in range(len(spec.buttons))
    var label = spec.buttons[i][0]
    add(props, {col: strlen(line) + 1, length: strlen(label),
          type: focus == i + first ? 'AvimDlgBtnFocus' : 'AvimDlgBtn'})
    line ..= label .. repeat(' ', gap)
  endfor
  add(out, {text: substitute(line, '\s\+$', '', ''), props: props})
  return out
enddef

# How many rows of the list fit, -1 when the dialog does not fit at all.
def Fit(): number
  # A button that is cut off cannot be told from the next one.
  if &columns < 36 || ButtonsWidth() > width
    return -1
  endif
  var was = checked
  var need = 0
  var fit = LIST_ROWS
  # Unchecking the box shows the list, both have to fit.
  for state in (HasCheck() ? [true, false] : [was])
    checked = state
    var items: list<string> = spec.Body(state).items
    var fixed = len(Build(0)) + (empty(items) ? 0 : 1)
    if !empty(items)
      fit = min([fit, &lines - 2 - fixed])
      if fit < min([2, len(items)])
        need = -1
      endif
    elseif fixed + 2 > &lines
      need = -1
    endif
  endfor
  checked = was
  return need < 0 ? -1 : max([fit, 0])
enddef

def Render()
  var lines = Build(shown_rows)
  popup_setoptions(dialog, {minheight: len(lines), maxheight: len(lines)})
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

def Filter(id: number, key: string): bool
  var scrolls = len(spec.Body(checked).items) > shown_rows
  if key == "\<Tab>" || key == "\<Right>" || (!scrolls && (key == "\<Down>" || key == 'j'))
    focus = (focus + 1) % Stops()
  elseif key == "\<S-Tab>" || key == "\<Left>" || (!scrolls && (key == "\<Up>" || key == 'k'))
    focus = (focus + Stops() - 1) % Stops()
  elseif key == "\<Down>" || key == 'j'
    scroll += 1
  elseif key == "\<Up>" || key == 'k'
    scroll -= 1
  elseif key == "\<Esc>" || key == "\<C-C>"
    Answer('')
    return true
  elseif key == "\<CR>" || key == ' ' || key == "\<NL>"
    if HasCheck() && focus == 0
      checked = !checked
      scroll = 0
    else
      Answer(spec.buttons[focus - (HasCheck() ? 1 : 0)][1])
      return true
    endif
  elseif has_key(spec.keys, key)
    Answer(spec.keys[key])
    return true
  else
    return true
  endif
  Render()
  return true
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

# Show a dialog.  "what" has: kind, title, lead (lines), check (the label of a
# checkbox or ''), Body (func(checked) giving {head, items}), buttons
# ([label, answer]), keys (key to answer), focus and Done(answer, checked).
# Cancel is the answer ''.  False when the window is too small.
export def Show(what: dict<any>): bool
  Close()
  SetupHighlight()
  spec = what
  checked = get(what, 'checked', true)
  focus = what.focus
  scroll = 0
  width = min([WIDTH, &columns - 4])
  tight = false
  shown_rows = Fit()
  if shown_rows < 0
    tight = true
    shown_rows = Fit()
  endif
  if shown_rows < 0
    return false
  endif
  var chars = &encoding == 'utf-8'
        ? [nr2char(0x2500), nr2char(0x2502), nr2char(0x2500), nr2char(0x2502),
          nr2char(0x256d), nr2char(0x256e), nr2char(0x256f), nr2char(0x2570)]
        : ['-', '|', '-', '|', '+', '+', '+', '+']
  HideCursor()
  dialog = popup_create([''], {
    zindex: 360, line: 1, col: 1, pos: 'topleft',
    minwidth: width, maxwidth: width, wrap: false,
    padding: [0, 1, 0, 1], border: [1, 1, 1, 1], borderchars: chars,
    borderhighlight: ['AvimDlgBorder'], highlight: 'AvimDlgNormal',
    modal: true, mapping: false, drag: false,
    filter: Filter, callback: OnClose,
  })
  if dialog == 0
    ShowCursor()
    return false
  endif
  shadow = popup_create([''], {zindex: 359, pos: 'topleft', line: 1, col: 1,
    highlight: 'AvimDlgShadow', wrap: false, focusable: false})
  Render()
  # The dialog can come from a message of the parent, while Vim already waits
  # for a key with mappings on: the first key would be mapped, and <Tab> would
  # press a button.  This ends that wait.
  feedkeys("\<Ignore>", 'n')
  return true
enddef

# --- quitting all sessions ------------------------------------------------

var seq = 0
var rows: list<dict<any>> = []
var incoming = ''
var changed = false
# The unsaved files of the other sessions are to be thrown away.
var discard_all = false
# ":qa!" throws away what is not written in this session.
var discard_own = false

export def Reset()
  Close()
  seq = 0
  rows = []
  incoming = ''
  changed = false
  discard_all = false
  discard_own = false
enddef

def Send(line: string)
  avim#session#SendLine(line)
enddef

# Ask the parent to quit all of aVim.  "how" is 'save' to write the files of
# this session first, 'discard' to throw them away and '' to ask.
export def Request(how: string = '')
  if IsOpen()
    return
  endif
  if how == 'save'
    var error = avim#SaveAll()
    if error != ''
      Warn('not quitting, ' .. error)
      return
    endif
  endif
  discard_all = false
  discard_own = how == 'discard'
  Send('QUIT')
enddef

def Warn(text: string)
  echohl ErrorMsg
  echomsg 'aVim: ' .. text
  echohl None
enddef

def TooSmall()
  Warn('window too small')
  Send($'QUITCANCEL {seq}')
enddef

# The lines the parent sends for a quit.  False when "line" is not one.
export def Feed(line: string): bool
  if incoming != ''
    if line ==# 'END'
      var what = incoming
      incoming = ''
      if what == 'quit'
        ShowQuit()
      else
        avim#session#ConfirmStaleDelete(rows)
      endif
      return true
    endif
    var parts = split(line, "\t", true)
    if len(parts) >= 6
      add(rows, {
        id: str2nr(parts[0]),
        name: parts[1],
        files: str2nr(parts[2]),
        commits: str2nr(parts[3]),
        running: parts[4] =~# '^1',
        comments: str2nr(matchstr(parts[4], ' \zs\d\+')),
        noreply: parts[5] ==# '1',
        unsaved: filter(parts[6 :], (_, v) => v != ''),
      })
    endif
    return true
  endif
  var word = matchstr(line, '^\a\+')
  var arg = matchstr(line, '^\a\+ \zs.*')
  if word ==# 'PREPARE'
    var names = [(avim#AgentRunning() ? '1 ' : '0 ') .. avim#comment#Total()]
          + avim#UnsavedNames()
    Send($'REPORT {str2nr(arg)} ' .. join(names, "\t"))
  elseif word ==# 'QUITINFO'
    seq = str2nr(arg)
    changed = matchstr(arg, ' \zs\d') ==# '1'
    rows = []
    incoming = 'quit'
  elseif line ==# 'STALEINFO'
    rows = []
    incoming = 'stale'
  elseif word ==# 'SAVE'
    var error = avim#SaveAll()
    Send($'SAVED {str2nr(arg)} ' .. (error == '' ? '1' : '0 ' .. substitute(error, '[\r\n]', ' ', 'g')))
  elseif word ==# 'QUITSAVED'
    # The files are written now, ask what a delete would lose again.
    Send('QUIT')
  elseif word ==# 'QUITFAIL'
    Warn('not quitting, ' .. arg)
  elseif word ==# 'EXIT'
    avim#session#Leave()
  else
    return false
  endif
  return true
enddef

# What removing the worktree of "r" would lose, one line for each thing.
export def Loses(r: dict<any>): list<string>
  if r.noreply
    return ['not responding, it is kept']
  endif
  if r.files < 0 || r.commits < 0
    return ['could not be checked']
  endif
  var out: list<string> = []
  if r.files > 0
    add(out, r.files == 1 ? '1 uncommitted file' : $'{r.files} uncommitted files')
  endif
  if r.commits > 0
    add(out, r.commits == 1 ? '1 commit on no other branch'
          : $'{r.commits} commits on no other branch')
  endif
  return empty(out) ? ['nothing to lose'] : out
enddef

def HasWork(r: dict<any>): bool
  return !r.noreply && (r.files != 0 || r.commits != 0)
enddef

export def Items(list: list<dict<any>>): list<string>
  var out: list<string> = []
  for r in list
    add(out, '  ' .. r.name)
    extend(out, mapnew(Loses(r), (_, l) => '      ' .. l))
  endfor
  return out
enddef

def Later(): list<dict<any>>
  return filter(copy(rows), (_, r) => r.id > 1)
enddef

def ShowQuit()
  if discard_own
    for r in rows
      if r.id == avim#session#Id()
        r.unsaved = []
      endif
    endfor
  endif
  var dirty = filter(copy(rows), (_, r) => !empty(r.unsaved))
  if empty(dirty) || discard_all
    ShowMain()
    return
  endif
  var items: list<string> = []
  for r in dirty
    add(items, '  ' .. r.name)
    extend(items, mapnew(r.unsaved, (_, f) => '      ' .. f))
  endfor
  if !Show({
        kind: 'unsaved',
        title: 'Unsaved changes',
        lead: ['These files are not written yet:'],
        check: '',
        Body: (_) => ({head: [], items: items}),
        buttons: [[' Save all ', 'save'], [' Discard ', 'discard'], [' Cancel ', '']],
        keys: {},
        focus: 0,
        Done: OnUnsaved,
      })
    TooSmall()
  endif
enddef

def OnUnsaved(what: string, _state: bool)
  if what == 'save' && avim#HasUntitled()
    # A file without a name is asked for one, as for a quit of one session.
    # That quits again once all of them have one.
    Send($'QUITCANCEL {seq}')
    avim#Quit('save')
  elseif what == 'save'
    var error = avim#SaveAll()
    if error != ''
      Warn('not quitting, ' .. error)
      Send($'QUITCANCEL {seq}')
      return
    endif
    Send($'QUITSAVE {seq}')
  elseif what == 'discard'
    discard_all = true
    ShowMain()
  else
    Send($'QUITCANCEL {seq}')
  endif
enddef

def ShowMain()
  var later = Later()
  var lead = empty(later) ? [] : ['All agent sessions will be closed.']
  if len(filter(copy(rows), (_, r) => r.running)) > 0
    add(lead, 'Running agents will be stopped.')
  endif
  var mute = filter(copy(rows), (_, r) => r.noreply)
  if !empty(mute)
    add(lead, 'Not responding: ' .. join(mapnew(mute, (_, r) => r.name), ', ')
          .. '. Its worktree is kept.')
  endif
  var commented = filter(copy(rows), (_, r) => r.comments > 0)
  if !empty(commented)
    var n = reduce(commented, (sum, r) => sum + r.comments, 0)
    add(lead, join(avim#comment#LostText(n))
          .. (len(rows) == 1 ? '' : ' In: '
          .. join(mapnew(commented, (_, r) => r.name), ', ') .. '.'))
  endif
  if changed
    insert(lead, 'Something changed since you were asked.')
  endif
  if !Show({
        kind: 'quit',
        title: 'Quit aVim?',
        lead: lead,
        check: empty(later) ? '' : 'Keep sessions and worktrees alive for later',
        checked: !changed,
        Body: (keep) => empty(later) ? {head: [], items: []}
          : keep ? {head: ['Agents stop now. Worktrees and branches stay, and '
              .. 'come back when aVim starts here.'], items: []}
          : {head: ['These worktrees will be removed and their branches '
              .. 'deleted, ignored files included:'], items: Items(later)},
        buttons: [[' Quit ', 'quit'], [' Cancel ', '']],
        keys: {},
        # On Cancel when it is shown again and when comments would be lost,
        # otherwise on Quit.
        focus: (empty(later) ? 0 : 1) + (changed || !empty(commented) ? 1 : 0),
        Done: OnMain,
      })
    TooSmall()
  endif
enddef

def OnMain(what: string, keep: bool)
  if what != 'quit'
    Send($'QUITCANCEL {seq}')
    return
  endif
  var later = Later()
  if keep || empty(later)
    Send($'QUITGO {seq} keep')
    return
  endif
  var work = filter(copy(later), (_, r) => HasWork(r))
  if empty(work)
    Send($'QUITGO {seq} delete')
    return
  endif
  if !ConfirmDelete('Delete this work?', 'This cannot be undone:', work,
        (yes: bool) => {
          Send(yes ? $'QUITGO {seq} delete' : $'QUITCANCEL {seq}')
        })
    TooSmall()
  endif
enddef

# The last question before work is deleted.  <CR> starts on Cancel.
export def ConfirmDelete(title: string, lead: string, list: list<dict<any>>,
    Then: func(bool)): bool
  var items = Items(list)
  return Show({
    kind: 'delete',
    title: title,
    lead: [lead],
    check: '',
    Body: (_) => ({head: [], items: items}),
    buttons: [[' Delete ', 'delete'], [' Cancel ', '']],
    keys: {},
    focus: 1,
    Done: (what: string, _: bool) => Then(what == 'delete'),
  })
enddef
