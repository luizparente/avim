vim9script

# Renaming a file or directory of the File Explorer in place, see
# |avim-rename|.
#
# Maintainer:	Luiz Parente
# Last Change:	2026 Dec 31
#
# The name is typed in a popup without a border that lies exactly over the name
# in the tree.  The buffer of the File Explorer is not edited.

var popup = 0
var name = ''
# The cursor, in characters.
var pcol = 0
var room = 0
# Called with the new name.  Returns why it cannot be used, or ''.
var Done: func(string): string
var saved_t_ve = ''

export def IsOpen(): bool
  return popup != 0 && !empty(popup_getpos(popup))
enddef

export def Popup(): number
  return popup
enddef

# What "path" is called after "old" was renamed to "new", when it is "old" or
# something below that directory.  Otherwise ''.
export def Moved(path: string, old: string, new: string): string
  var rest = strpart(path, strlen(old))
  if stridx(path, old) != 0
        || (rest != '' && rest !~ (has('win32') ? '^[/\\]' : '^/'))
    return ''
  endif
  return new .. rest
enddef

# Edit "old", which is at byte "col" of line "lnum" in window "win".  The input
# is "width" cells wide, more when the name needs it.
export def Start(win: number, lnum: number, col: number, width: number,
    old: string, isdir: bool, Callback: func(string): string)
  var pos = screenpos(win, lnum, col)
  if IsOpen() || pos.row == 0
    return
  endif
  name = old
  # Before the extension, that is the part that usually changes.  A directory
  # has none.
  pcol = strchars(isdir ? old : fnamemodify(old, ':r'))
  if pcol == 0
    pcol = strchars(old)
  endif
  room = width
  Done = Callback
  avim#colors#DefineDialog()
  highlight default AvimDlgInput ctermbg=238 guibg=#2c313a
  for [type, pri] in [['AvimDlgInput', 0], ['AvimDlgCursor', 100]]
    if empty(prop_type_get(type))
      prop_type_add(type, {highlight: type, priority: pri})
    endif
  endfor
  saved_t_ve = &t_ve
  &t_ve = ''
  popup = popup_create([''], {
    zindex: 300,
    line: pos.row,
    col: pos.col,
    pos: 'topleft',
    fixed: true,
    wrap: false,
    highlight: 'AvimDlgInput',
    modal: true,
    mapping: false,
    drag: false,
    filter: Filter,
    callback: OnClose,
  })
  # The input would no longer be over the name.
  augroup avim_rename
    autocmd!
    autocmd VimResized * Close()
  augroup END
  Render()
enddef

export def Close()
  if popup != 0
    popup_close(popup)
  endif
enddef

# Also called when something else closed the popup, such as CTRL-C.
def OnClose(id: number, _result: any)
  popup = 0
  autocmd! avim_rename
  &t_ve = saved_t_ve
  avim#SyncCursor()
  avim#RedrawFiles()
enddef

def Render()
  var width = max([room, min([strdisplaywidth(name) + 1,
        &columns - popup_getoptions(popup).col])])
  # Show the part of a long name that has the cursor.
  var from = 0
  while from < pcol
        && strdisplaywidth(strcharpart(name, from, pcol - from)) > width - 1
    from += 1
  endwhile
  var line = strcharpart(name, from)
  while strdisplaywidth(line) > width
    line = strcharpart(line, 0, strchars(line) - 1)
  endwhile
  line ..= repeat(' ', width - strdisplaywidth(line))
  popup_setoptions(popup, {minwidth: width, maxwidth: width})
  popup_settext(popup, [{text: line, props: [{
        col: byteidx(line, pcol - from) + 1,
        length: strlen(strcharpart(line, pcol - from, 1)),
        type: 'AvimDlgCursor'}]}])
enddef

def Accept()
  var error = Done(name)
  if error == ''
    Close()
    return
  endif
  echohl ErrorMsg
  echomsg 'aVim: ' .. error
  echohl None
enddef

def Filter(id: number, key: string): bool
  var before = strcharpart(name, 0, pcol)
  var after = strcharpart(name, pcol)
  var c = char2nr(key)
  if key == "\<Esc>"
    Close()
    return true
  elseif key == "\<CR>" || key == "\<NL>"
    Accept()
    return true
  elseif key == "\<BS>" || key == "\<C-H>" || key == "\x7f"
    if pcol > 0
      name = strcharpart(before, 0, pcol - 1) .. after
      pcol -= 1
    endif
  elseif key == "\<Del>"
    name = before .. strcharpart(after, 1)
  elseif key == "\<Left>"
    pcol = max([0, pcol - 1])
  elseif key == "\<Right>"
    pcol = min([strchars(name), pcol + 1])
  elseif key == "\<Home>" || key == "\<C-A>"
    pcol = 0
  elseif key == "\<End>" || key == "\<C-E>"
    pcol = strchars(name)
  elseif key == "\<C-U>"
    name = after
    pcol = 0
  elseif c >= 32 && c != 127 && (c < 128 || c >= 160)
    var text = substitute(key, '[[:cntrl:]]', '', 'g')
    name = before .. text .. after
    pcol += strchars(text)
  endif
  Render()
  return true
enddef

# vim: sw=2 sts=2 et
