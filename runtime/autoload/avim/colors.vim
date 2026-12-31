vim9script

# aVim: the colors
#
# Maintainer:	Luiz Parente
# Last Change:	2026 Dec 30
#
# The palette of the "avim" color scheme (runtime/colors/avim.vim) and of the
# aVim highlight groups, in one place.  Every color is a pair: the RGB value,
# used in the GUI and with 'termguicolors', and a fixed color of the 256 color
# palette, used otherwise.  The second one is never one of the 16 colors with
# index 0-15: those are in the palette of the terminal, and a terminal theme
# changes them.
#
# See ":help avim-colors".

# name: [RGB, 256 color index]
const PALETTE: dict<list<any>> = {
  # the green of the ribbon, the borders and the Standard Mode
  brand: ['#b7c83d', 149],
  on_brand: ['#04200a', 16],
  brand_dim: ['#14501a', 22],
  mode_input: ['#ff2b2b', 196],
  mode_select: ['#2b7bff', 33],
  # text
  bg: ['#16181d', 234],
  bg_alt: ['#1e2128', 235],
  bg_menu: ['#21252b', 236],
  bg_visual: ['#2c313c', 237],
  bg_select: ['#3e4451', 238],
  fg: ['#abb2bf', 249],
  fg_bright: ['#dcdfe4', 254],
  comment: ['#5c6370', 241],
  faint: ['#4b5263', 240],
  dim: ['#7f848e', 244],
  # the colors of the syntax and of the changes
  red: ['#e06c75', 204],
  dark_red: ['#be5046', 131],
  orange: ['#d19a66', 173],
  yellow: ['#e5c07b', 180],
  green: ['#98c379', 114],
  cyan: ['#56b6c2', 73],
  blue: ['#61afef', 75],
  purple: ['#c678dd', 176],
  # "Keyword" in Visual Studio's dark theme, for code text only.
  # Control-flow words are a lighter lavender there; Vim keeps every
  # keyword in one group.
  keyword: ['#569cd6', 74],
  # the Diff Explorer and the tabs
  # the name and the icon of a directory
  dir: ['#8174d8', 104],
  count_fg: ['#abb2bf', 252],
  count_bg: ['#3e4451', 238],
  tab_fg: ['#9a9a9a', 245],
  tab_bg: ['#1e1e1e', 235],
  tab_active_bg: ['#303030', 238],
  diff_add_bg: ['#0f3320', 22],
  diff_del_bg: ['#4a1519', 52],
  diff_comment_bg: ['#1f4e79', 24],
  diff_del_fg: ['#ffb3b8', 217],
  diff_change_bg: ['#1d2a3d', 236],
  diff_text_bg: ['#2f4a6b', 24],
  error_bg: ['#5a1d22', 52],
}

# Accents for Session 2 and later.  The hex values are the same list as
# sup_accents[] in src/avimsup.c.  The parent sends only the hex.  cterm is a
# 256-color index of 16 or more.  dim is a dark cell for the unfocused row.
# Text drawn on an accent is #04200a, cterm 16.
const ACCENTS: dict<dict<any>> = {
  '#61afef': {cterm: 75, dim: '#0d3352', dimct: 24},
  '#e5c07b': {cterm: 180, dim: '#3d3014', dimct: 94},
  '#c678dd': {cterm: 176, dim: '#3a1844', dimct: 53},
  '#56b6c2': {cterm: 73, dim: '#0e3336', dimct: 23},
  '#e06c75': {cterm: 204, dim: '#3d1418', dimct: 52},
  '#d19a66': {cterm: 173, dim: '#3a2410', dimct: 58},
  '#98c379': {cterm: 114, dim: '#143018', dimct: 22},
  '#8174d8': {cterm: 104, dim: '#241848', dimct: 54},
}

var accent_hex = ''
var accent_cterm = 0
var accent_dim = ''
var accent_dim_cterm = 0

# The 16 colors of the Built-In Terminal, for 'termguicolors'.
const ANSI_COLORS = [
  '#1e2127', '#e06c75', '#98c379', '#e5c07b',
  '#61afef', '#c678dd', '#56b6c2', '#abb2bf',
  '#5c6370', '#ef8a92', '#b1d98f', '#f0d092',
  '#7bbcf5', '#d791ea', '#71c7d3', '#dcdfe4',
]

def Gui(name: string): string
  return empty(name) ? 'NONE' : PALETTE[name][0]
enddef

def Cterm(name: string): string
  return empty(name) ? 'NONE' : string(PALETTE[name][1])
enddef

# Define a highlight group from names of the palette, "" is no color.  "attr"
# is for both "cterm" and "gui".
def Hl(group: string, fg: string, bg: string, attr = 'NONE', dflt = false)
  execute 'highlight' .. (dflt ? ' default ' : ' ') .. group
        .. ' ctermfg=' .. Cterm(fg) .. ' ctermbg=' .. Cterm(bg)
        .. ' cterm=' .. attr
        .. ' guifg=' .. Gui(fg) .. ' guibg=' .. Gui(bg) .. ' gui=' .. attr
enddef

# The groups for the text, for the "avim" color scheme.  Called after
# ":highlight clear".
export def Define()
  # "fg bg attr" for each group.  The groups that link to these keep doing so.
  const groups: list<list<string>> = [
    ['Normal', 'fg', 'bg', 'NONE'],
    ['NonText', 'faint', '', 'NONE'],
    ['EndOfBuffer', 'faint', '', 'NONE'],
    ['SpecialKey', 'faint', '', 'NONE'],
    ['Conceal', 'faint', '', 'NONE'],
    ['Comment', 'comment', '', 'NONE'],
    ['Constant', 'orange', '', 'NONE'],
    ['String', 'green', '', 'NONE'],
    ['Identifier', 'red', '', 'NONE'],
    ['Function', 'blue', '', 'NONE'],
    ['Statement', 'keyword', '', 'NONE'],
    ['PreProc', 'cyan', '', 'NONE'],
    ['Type', 'yellow', '', 'NONE'],
    ['Special', 'dark_red', '', 'NONE'],
    ['Underlined', 'blue', '', 'underline'],
    ['Ignore', 'faint', '', 'NONE'],
    ['Error', 'fg_bright', 'error_bg', 'NONE'],
    ['Todo', 'purple', '', 'bold'],
    ['ErrorMsg', 'red', '', 'bold'],
    ['WarningMsg', 'yellow', '', 'NONE'],
    ['MoreMsg', 'green', '', 'NONE'],
    ['ModeMsg', 'fg', '', 'bold'],
    ['Question', 'green', '', 'NONE'],
    ['Title', 'green', '', 'bold'],
    ['Directory', 'blue', '', 'NONE'],
    ['LineNr', 'faint', '', 'NONE'],
    ['CursorLineNr', 'fg', '', 'bold'],
    ['SignColumn', 'faint', '', 'NONE'],
    ['FoldColumn', 'faint', '', 'NONE'],
    ['Folded', 'dim', 'bg_alt', 'NONE'],
    ['CursorLine', '', 'bg_alt', 'NONE'],
    ['CursorColumn', '', 'bg_alt', 'NONE'],
    ['ColorColumn', '', 'bg_alt', 'NONE'],
    ['Visual', '', 'bg_visual', 'NONE'],
    ['VisualNOS', '', 'bg_visual', 'NONE'],
    ['Search', 'bg', 'yellow', 'NONE'],
    ['IncSearch', 'bg', 'orange', 'NONE'],
    ['CurSearch', 'bg', 'orange', 'NONE'],
    ['MatchParen', 'purple', 'bg_select', 'bold'],
    ['QuickFixLine', '', 'bg_select', 'NONE'],
    ['WildMenu', 'bg', 'yellow', 'bold'],
    ['Pmenu', 'fg', 'bg_menu', 'NONE'],
    ['PmenuSel', 'fg_bright', 'bg_select', 'NONE'],
    ['PmenuKind', 'cyan', 'bg_menu', 'NONE'],
    ['PmenuKindSel', 'cyan', 'bg_select', 'NONE'],
    ['PmenuExtra', 'dim', 'bg_menu', 'NONE'],
    ['PmenuExtraSel', 'dim', 'bg_select', 'NONE'],
    ['PmenuMatch', 'yellow', 'bg_menu', 'bold'],
    ['PmenuMatchSel', 'yellow', 'bg_select', 'bold'],
    ['PmenuSbar', '', 'bg_select', 'NONE'],
    ['PmenuThumb', '', 'dim', 'NONE'],
    ['PmenuBorder', 'dim', 'bg_menu', 'NONE'],
    ['PmenuShadow', '', 'bg_alt', 'NONE'],
    ['ToolbarLine', '', 'bg_alt', 'NONE'],
    ['ToolbarButton', 'bg', 'dim', 'bold'],
    ['DiffAdd', '', 'diff_add_bg', 'NONE'],
    ['DiffChange', '', 'diff_change_bg', 'NONE'],
    ['DiffDelete', 'diff_del_fg', 'diff_del_bg', 'NONE'],
    ['DiffText', '', 'diff_text_bg', 'bold'],
    ['Added', 'green', '', 'NONE'],
    ['Changed', 'yellow', '', 'NONE'],
    ['Removed', 'red', '', 'NONE'],
  ]
  for [group, fg, bg, attr] in groups
    Hl(group, fg, bg, attr)
  endfor
  # Misspelled words are underlined, in a color of their own with 'termguicolors'.
  for [group, color] in [['SpellBad', 'red'], ['SpellCap', 'yellow'],
        ['SpellLocal', 'green'], ['SpellRare', 'purple']]
    execute 'highlight ' .. group .. ' ctermfg=' .. Cterm(color)
          .. ' ctermbg=NONE cterm=underline guifg=NONE guibg=NONE gui=undercurl guisp=' .. Gui(color)
  endfor
  # The text of the Built-In Terminal has the colors of the rest.
  highlight! link Terminal Normal
  highlight! link TerminalNC Normal
  # ":help terminal-colors": for 'termguicolors' and the GUI.  A list that the
  # user set is not replaced.  It is taken away again when another color
  # scheme is loaded, as the scheme would not know about it.
  if !exists('g:terminal_ansi_colors') || g:terminal_ansi_colors == ANSI_COLORS
    g:terminal_ansi_colors = copy(ANSI_COLORS)
    augroup avim_colors
      autocmd!
      autocmd ColorSchemePre * ForgetAnsiColors()
    augroup END
  endif
enddef

def ForgetAnsiColors()
  if exists('g:terminal_ansi_colors') && g:terminal_ansi_colors == ANSI_COLORS
    unlet g:terminal_ansi_colors
  endif
enddef

# The groups of the panels and of the changes: the ribbon, the borders, the
# explorers and the tabs.  Called when the layout is made and after a color
# scheme was loaded.
export def DefineUI()
  # The Diff Explorer.  "default" so that a color scheme can override.
  Hl('AvimTitle', 'brand', '', 'bold', true)
  Hl('AvimBranch', 'purple', '', 'NONE', true)
  Hl('AvimSection', 'dir', '', 'bold', true)
  Hl('AvimCount', 'count_fg', 'count_bg', 'NONE', true)
  highlight default link AvimName Normal
  Hl('AvimDir', 'dim', '', 'NONE', true)
  Hl('AvimAdd', 'green', '', 'NONE', true)
  Hl('AvimDel', 'red', '', 'NONE', true)
  Hl('AvimMod', 'yellow', '', 'NONE', true)
  Hl('AvimNew', 'cyan', '', 'NONE', true)
  Hl('AvimOther', 'purple', '', 'NONE', true)
  Hl('AvimDirIcon', 'dir', '', 'NONE', true)
  Hl('AvimFileIcon', 'green', '', 'NONE', true)
  # The line with the cursor in the explorers: the green of the ribbon.  The
  # one for when the cursor is in another panel is dim.
  Hl('AvimSelected', 'on_brand', 'brand', 'bold', true)
  Hl('AvimSelectedNC', '', 'brand_dim', 'NONE', true)

  # Main Panel tabs and the inline diffs.
  Hl('AvimTab', 'tab_fg', 'tab_bg', 'NONE', true)
  Hl('AvimTabActive', 'brand', 'tab_active_bg', 'bold', true)
  Hl('AvimTabFill', 'tab_fg', 'tab_bg', 'NONE', true)
  Hl('AvimDiffAdd', '', 'diff_add_bg', 'NONE', true)
  Hl('AvimDiffComment', '', 'diff_comment_bg', 'NONE', true)
  Hl('AvimDiffDel', 'diff_del_fg', 'diff_del_bg', 'NONE', true)

  # The label with the mode, in the bottom right corner.
  Hl('AvimModeStandard', 'brand', '', 'bold', true)
  Hl('AvimModeInput', 'mode_input', '', 'bold', true)
  Hl('AvimModeSelect', 'mode_select', '', 'bold', true)

  # The green ribbon at the top.
  Hl('AvimRibbon', 'on_brand', 'brand', 'bold', true)

  # Slim "terminal green" borders, the same green as the ribbon.  Not
  # "default": this is the aVim look, also after ":colorscheme".
  for group in ['StatusLine', 'StatusLineTerm', 'StatusLineNC', 'StatusLineTermNC', 'VertSplit']
    Hl(group, 'brand', '')
  endfor
  for group in ['TabLine', 'TabLineSel', 'TabLineFill']
    Hl(group, 'on_brand', 'brand', 'bold')
  endfor
  if accent_hex != ''
    ApplyAccentUI()
  endif
enddef

def Paint(group: string, fg: string, fg_ct: number, bg: string, bg_ct: number, attr: string)
  execute 'highlight ' .. group
        .. ' ctermfg=' .. (fg == '' ? 'NONE' : string(fg_ct))
        .. ' ctermbg=' .. (bg == '' ? 'NONE' : string(bg_ct))
        .. ' cterm=' .. attr
        .. ' guifg=' .. (fg == '' ? 'NONE' : fg)
        .. ' guibg=' .. (bg == '' ? 'NONE' : bg)
        .. ' gui=' .. attr
enddef

# Ribbon, borders, Standard mode, the selected row, the active tab and the
# tab line.  Only when a session accent is set, so Session 1 stays the brand.
def ApplyAccentUI()
  var on = '#04200a'
  Paint('AvimRibbon', on, 16, accent_hex, accent_cterm, 'bold')
  for group in ['StatusLine', 'StatusLineTerm', 'StatusLineNC', 'StatusLineTermNC', 'VertSplit']
    Paint(group, accent_hex, accent_cterm, '', 0, 'NONE')
  endfor
  Paint('AvimModeStandard', accent_hex, accent_cterm, '', 0, 'bold')
  Paint('AvimSelected', on, 16, accent_hex, accent_cterm, 'bold')
  Paint('AvimSelectedNC', '', 0, accent_dim, accent_dim_cterm, 'NONE')
  Paint('AvimTabActive', accent_hex, accent_cterm, '#303030', 238, 'bold')
  for group in ['TabLine', 'TabLineSel', 'TabLineFill']
    Paint(group, on, 16, accent_hex, accent_cterm, 'bold')
  endfor
enddef

def DialogColors(force: bool)
  var plain = !force && accent_hex == ''
  var word = plain ? 'highlight default ' : 'highlight '
  var fg = accent_hex == '' ? '#b7c83d' : accent_hex
  var fgct = accent_hex == '' ? 149 : accent_cterm
  var dim = accent_hex == '' ? '#14501a' : accent_dim
  var dimct = accent_hex == '' ? 22 : accent_dim_cterm
  execute 'highlight default AvimDlgNormal ctermfg=252 ctermbg=235 guifg=#abb2bf guibg=#1e2127'
  execute word .. 'AvimDlgBorder ctermfg=' .. fgct .. ' ctermbg=235 guifg=' .. fg .. ' guibg=#1e2127'
  execute word .. 'AvimDlgTitle ctermfg=' .. fgct .. ' guifg=' .. fg .. ' cterm=bold gui=bold'
  execute word .. 'AvimDlgLabelFocus ctermfg=' .. fgct .. ' guifg=' .. fg .. ' cterm=bold gui=bold'
  execute word .. 'AvimDlgBox ctermfg=' .. fgct .. ' guifg=' .. fg
  execute word .. 'AvimDlgSel ctermfg=16 ctermbg=' .. fgct .. ' guifg=#04200a guibg=' .. fg .. ' cterm=bold gui=bold'
  execute word .. 'AvimDlgSelNC ctermbg=' .. dimct .. ' guibg=' .. dim
  execute word .. 'AvimDlgCursor ctermfg=16 ctermbg=' .. fgct .. ' guifg=#04200a guibg=' .. fg
  execute word .. 'AvimDlgMatch ctermfg=' .. fgct .. ' guifg=' .. fg .. ' cterm=bold gui=bold'
  execute word .. 'AvimDlgBtn ctermfg=' .. fgct .. ' ctermbg=' .. dimct .. ' guifg=' .. fg .. ' guibg=' .. dim .. ' cterm=bold gui=bold'
  execute word .. 'link AvimDlgBtnFocus AvimDlgSel'
enddef

# The accent of the dialogs.  "default" on Session 1, so a color scheme can
# set the group first.  A session accent is forced, so a later dialog cannot
# put the brand green back.
export def DefineDialog()
  DialogColors(false)
enddef

export def UseAccent(hex: string)
  if !has_key(ACCENTS, hex)
    accent_hex = ''
    return
  endif
  accent_hex = hex
  accent_cterm = ACCENTS[hex].cterm
  accent_dim = ACCENTS[hex].dim
  accent_dim_cterm = ACCENTS[hex].dimct
enddef

export def UseEnvAccent()
  var hex = getenv('AVIM_SESSION_ACCENT')
  if type(hex) != v:t_string || hex == ''
    return
  endif
  UseAccent(hex)
enddef

export def AccentCterm(hex: string): string
  if hex == '' || !has_key(ACCENTS, hex)
    return '149'
  endif
  return string(ACCENTS[hex].cterm)
enddef

export def AccentList(): list<string>
  return keys(ACCENTS)
enddef

# Put the brand colors back.  DefineUI() uses "highlight default", which does
# not replace a group an accent already set.
export def ResetAccent()
  accent_hex = ''
  Hl('AvimRibbon', 'on_brand', 'brand', 'bold', false)
  for group in ['StatusLine', 'StatusLineTerm', 'StatusLineNC', 'StatusLineTermNC', 'VertSplit']
    Hl(group, 'brand', '', 'NONE', false)
  endfor
  Hl('AvimModeStandard', 'brand', '', 'bold', false)
  Hl('AvimSelected', 'on_brand', 'brand', 'bold', false)
  Hl('AvimSelectedNC', '', 'brand_dim', 'NONE', false)
  Hl('AvimTabActive', 'brand', 'tab_active_bg', 'bold', false)
  for group in ['TabLine', 'TabLineSel', 'TabLineFill']
    Hl(group, 'on_brand', 'brand', 'bold', false)
  endfor
  DialogColors(true)
enddef

# The environment variables that tell which terminal this is.
const ENV_NAMES = ['COLORTERM', 'TERM', 'TERM_PROGRAM', 'TMUX', 'STY',
  'WT_SESSION', 'KITTY_WINDOW_ID', 'KONSOLE_VERSION', 'WEZTERM_EXECUTABLE',
  'GHOSTTY_RESOURCES_DIR', 'VTE_VERSION']

# True when the terminal that is described by the environment "env" (the
# values of the variables named in ENV_NAMES, empty when not set) is known to
# draw 24-bit colors.  Everything that is not known to be able to is "no": a
# terminal that gets colors it cannot draw shows the wrong ones, and without
# 'termguicolors' the colors are the ones of the 256 color palette, which
# are right in every terminal that has one.
export def TrueColorTerminal(env: dict<string>): bool
  var term = get(env, 'TERM', '')
  var prog = get(env, 'TERM_PROGRAM', '')
  var in_tmux = !empty(get(env, 'TMUX', ''))

  # Terminals that do not, also when COLORTERM was exported by a login file.
  # The Terminal of macOS does not say, in a way that can be trusted, that it
  # draws 24-bit colors.  It can be turned on with g:avim_termguicolors.
  if term == 'linux' || term == 'dumb' || term =~# '^\(vt\d\|rxvt\)'
        || prog == 'Apple_Terminal'
    return false
  endif
  # GNU screen, it has to be told (tmux does not set "STY").
  if term =~# '^screen' && !in_tmux && !empty(get(env, 'STY', ''))
    return false
  endif

  var colorterm = tolower(get(env, 'COLORTERM', ''))
  if colorterm == 'truecolor' || colorterm == '24bit'
    return true
  endif
  if term =~# '-\(direct\|truecolor\|24bit\)$'
    return true
  endif
  # The rest of the environment is the one of the terminal that tmux was
  # started in, which may not be the one that is used now.
  if in_tmux
    return false
  endif
  if index(['xterm-kitty', 'xterm-ghostty', 'ghostty', 'alacritty', 'wezterm',
        'foot', 'foot-extra'], term) >= 0
    return true
  endif
  if index(['ghostty', 'WezTerm', 'iTerm.app', 'vscode'], prog) >= 0
    return true
  endif
  for name in ['WT_SESSION', 'KITTY_WINDOW_ID', 'KONSOLE_VERSION',
        'WEZTERM_EXECUTABLE', 'GHOSTTY_RESOURCES_DIR']
    if !empty(get(env, name, ''))
      return true
    endif
  endfor
  return str2nr(get(env, 'VTE_VERSION', '')) >= 3600
enddef

# True when the terminal that Vim runs in is known to draw 24-bit colors.
def DetectTrueColor(): bool
  # The console of Windows, with +vtp: "has('vcon')" is true when it has
  # 24-bit colors (Windows 10 1703 and later).
  if has('vcon')
    return true
  endif
  var env: dict<string> = {}
  for name in ENV_NAMES
    env[name] = getenv(name) ?? ''
  endfor
  return TrueColorTerminal(env)
enddef

# Use the RGB colors (the "gui" ones) in the terminal when the terminal can
# draw them.  They are the colors that the palette of a terminal theme cannot
# change.  g:avim_termguicolors is "auto" (the default), "on" or "off".  Not
# when 'termguicolors' was set by the user.
export def SetupTrueColor()
  if has('gui_running') || !has('termguicolors') || &termguicolors
    return
  endif
  var mode = get(g:, 'avim_termguicolors', 'auto')
  var want = type(mode) == v:t_string ? tolower(mode) : (empty(mode) ? 'off' : 'on')
  if want == 'off'
    return
  endif
  if want != 'on'
    # "set notermguicolors" in a vimrc is a choice, "auto" keeps it.
    if execute('verbose set termguicolors?') =~# 'Last set from'
      return
    endif
    if !DetectTrueColor()
      return
    endif
  endif
  &termguicolors = true
enddef
