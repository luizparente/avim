" aVim: the Agentic Vim window layout.  See ":help avim".
" Maintainer:	Luiz Parente
" Last Change:	2026 Dec 14

if exists('g:loaded_avim') || &compatible || !has('vim9script')
  finish
endif
let g:loaded_avim = 1

augroup avim_start
  autocmd!
  " ++nested: opening files from here must trigger the autocommands that a file
  " needs, such as the ones for 'filetype' and for the tabs.
  autocmd VimEnter * ++once ++nested call avim#Start()
augroup END
