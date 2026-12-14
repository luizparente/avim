" aVim: the Agentic Vim window layout.  See ":help avim".
" Maintainer:	Luiz Parente
" Last Change:	2026 Dec 14

if exists('g:loaded_avim') || &compatible || !has('vim9script')
  finish
endif
let g:loaded_avim = 1

augroup avim_start
  autocmd!
  autocmd VimEnter * ++once call avim#Start()
augroup END
