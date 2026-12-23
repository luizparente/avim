vim9script

# aVim: the colors of the Agent and of the Built-In Terminal in Standard Mode
#
# Maintainer:	Luiz Parente
# Last Change:	2026 Dec 23
#
# Out of Input Mode those panels are a copy of the helper's screen in a
# buffer.  The compositor sends the colors of each row with its text, and here
# they become text properties.  A panel that does not have the cursor is
# still drawn in grey.

# A program can use any number of colors, highlight groups are limited.
const MAX_COLORS = 2000
const CUBE = [0, 95, 135, 175, 215, 255]

# The groups that were made, by name, to define them again.
var groups: dict<list<any>> = {}

def Distance(a: list<number>, b: list<number>): number
  return (a[0] - b[0]) * (a[0] - b[0]) + (a[1] - b[1]) * (a[1] - b[1])
        + (a[2] - b[2]) * (a[2] - b[2])
enddef

# The nearest of the 256 colors, for a terminal without 'termguicolors'.  Not
# one of the first 16, a terminal theme changes those.
def Cterm(hex: string): string
  if empty(hex) || str2nr(&t_Co) < 256
    return 'NONE'
  endif
  var rgb = [str2nr(hex[0 : 1], 16), str2nr(hex[2 : 3], 16),
        str2nr(hex[4 : 5], 16)]
  var at = mapnew(rgb, (_, v) => v < 48 ? 0 : v < 115 ? 1 : (v - 35) / 40)
  var grey = min([23, max([0, ((rgb[0] + rgb[1] + rgb[2]) / 3 - 3) / 10])])
  var level = 8 + 10 * grey
  if Distance(rgb, [level, level, level])
        < Distance(rgb, [CUBE[at[0]], CUBE[at[1]], CUBE[at[2]]])
    return string(232 + grey)
  endif
  return string(16 + 36 * at[0] + 6 * at[1] + at[2])
enddef

def Define(name: string, fg: string, bg: string, flags: number)
  var attrs: list<string> = []

  if and(flags, 1) != 0
    add(attrs, 'bold')
  endif
  if and(flags, 2) != 0
    add(attrs, 'italic')
  endif
  if and(flags, 4) != 0
    add(attrs, 'underline')
  endif
  if and(flags, 8) != 0
    add(attrs, 'strikethrough')
  endif
  var attr = empty(attrs) ? 'NONE' : join(attrs, ',')
  execute 'highlight ' .. name
        .. ' ctermfg=' .. Cterm(fg) .. ' ctermbg=' .. Cterm(bg)
        .. ' cterm=' .. attr
        .. ' guifg=#' .. fg .. ' guibg=' .. (empty(bg) ? 'NONE' : '#' .. bg)
        .. ' gui=' .. attr
enddef

# The text property type for a color, "" when there are too many.
def Group(fg: string, bg: string, flags: number): string
  var name = 'AvimT_' .. fg .. '_' .. bg .. '_' .. flags

  if !has_key(groups, name)
    if len(groups) >= MAX_COLORS
      return ''
    endif
    Define(name, fg, bg, flags)
    groups[name] = [fg, bg, flags]
  endif
  if empty(prop_type_get(name))
    prop_type_add(name, {highlight: name})
  endif
  return name
enddef

# Color the lines of buffer "nr".  "rows" has, for each line, the runs that
# the compositor sends: "col,len,fg,bg,attr;".  With "only" the other lines,
# counted from zero, are left alone.
export def Paint(nr: number, rows: list<string>, only: list<number> = [])
  var lines = getbufline(nr, 1, '$')
  var found: dict<list<list<number>>> = {}

  if empty(lines)
    return
  endif
  if empty(only)
    prop_clear(1, len(lines), {bufnr: nr})
  endif
  for i in empty(only) ? range(min([len(rows), len(lines)])) : only
    if i >= len(rows) || i >= len(lines)
      continue
    endif
    if !empty(only)
      prop_clear(i + 1, i + 1, {bufnr: nr})
    endif
    var past = len(lines[i]) + 1
    for run in split(rows[i], ';')
      var f = split(run, ',', true)
      if len(f) != 5 || f[2] !~ '^\x\{6}$' || f[3] !~ '^\(\x\{6}\)\?$'
        continue
      endif
      var col = str2nr(f[0])
      var end = min([col + str2nr(f[1]), past])
      if col < 1 || col >= end
        continue
      endif
      var name = Group(f[2], f[3], str2nr(f[4]))
      if name == ''
        continue
      endif
      if !has_key(found, name)
        found[name] = []
      endif
      add(found[name], [i + 1, col, i + 1, end])
    endfor
  endfor
  for [name, places] in items(found)
    prop_add_list({type: name, bufnr: nr}, places)
  endfor
enddef

# ":highlight clear", which a color scheme does, takes the colors away.
export def Redefine()
  for [name, color] in items(groups)
    Define(name, color[0], color[1], color[2])
  endfor
enddef
