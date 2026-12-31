" ~/.avimrc: the settings of aVim.
"
" aVim reads this file when it starts.  While it exists, ~/.vimrc and the other
" vimrc files are not read, unless this file does that.  aVim or its installer
" made it.  It is yours to edit.   :settings   only changes its own lines below.
"
" The help is in  :help avimrc  and  :help avim

@BASE@

" What aVim starts with, change it here or with  :settings
" get() keeps a value that was set above, for example in your vimrc.
"
" The command to run in the Agent tab, '' to choose one every time:
let g:avim_harness = get(g:, 'avim_harness', '')
" The explorer at the left, 'diff' or 'files':
let g:avim_explorer = get(g:, 'avim_explorer', 'diff')
" The Built-In Terminal, 'visible' or 'hidden':
let g:avim_terminal = get(g:, 'avim_terminal', 'visible')

" More settings, remove the " in front of a line to use it.
"
" Markers that work in any font, instead of Nerd Font icons:
" let g:avim_icons = 'plain'
"
" 24-bit colors: 'auto', 'on' or 'off':
" let g:avim_termguicolors = 'auto'
"
" More keys that open the Commit Dialog, and that leave the job in a terminal:
" let g:avim_commit_key = '<C-g>'
" let g:avim_leave_key = '<F9>'
