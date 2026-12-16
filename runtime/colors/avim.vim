" Name:         avim
" Description:  The dark color scheme of aVim.  Every color is an RGB value for
"               'termguicolors' and the GUI, and a fixed color of the 256 color
"               palette otherwise, never one of the 16 colors that a terminal
"               theme can change.  See ":help avim-colors".
" Maintainer:   Luiz Parente
" Last Change:  2026 Dec 16

set background=dark

hi clear
if exists('syntax_on')
  syntax reset
endif
let g:colors_name = 'avim'

call avim#colors#Define()

" vim: sw=2
