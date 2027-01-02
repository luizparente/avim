vim9script

# aVim: the colors of the code in a document, for the page of ":preview"
#
# Maintainer:	Luiz Parente
# Last Change:	2027 Jan 02
#
# The server runs this in a Vim of its own, without a terminal:
#
#	avim -u NONE -i NONE -n -N -es -S paint.vim
#
# $AVIM_PAINT_FILE has the pieces of code.  Before each is a line with its
# language, a Tab and the number of lines.  What is written has a line for each
# of these, in the same order: how many UTF-16 units, which is how JavaScript
# counts, have which color.  "4 7k 3" is 4 without one, 7 that are a keyword and
# 3 without one.  The page has the colors, for a light and a dark screen.

set nomodeline noswapfile encoding=utf-8 synmaxcol=1000
# Nothing of the user is run here.
&runtimepath = $VIMRUNTIME
&packpath = ''

const OUT = '/dev/stdout'
const SECONDS = 6.0

# The names that are used in documents for what Vim calls different.  A file
# name extension, such as "py", needs no entry.
const LANGUAGES = {
  'bash': 'sh', 'shell': 'sh', 'console': 'sh', 'shell-session': 'sh',
  'sh-session': 'sh', 'zsh': 'zsh', 'c++': 'cpp', 'c#': 'cs', 'csharp': 'cs',
  'f#': 'fsharp', 'golang': 'go', 'node': 'javascript', 'jsonc': 'jsonc',
  'json5': 'json5', 'yml': 'yaml', 'docker': 'dockerfile',
  'objective-c': 'objc', 'objectivec': 'objc', 'obj-c': 'objc',
  'powershell': 'ps1', 'pwsh': 'ps1', 'viml': 'vim', 'vimscript': 'vim',
  'vim9script': 'vim', 'makefile': 'make', 'patch': 'diff', 'udiff': 'diff',
  'asm': 'asm', 'assembly': 'asm', 'protobuf': 'proto', 'terraform':
  'terraform', 'hcl': 'hcl', 'ini': 'dosini', 'latex': 'tex', 'batch':
  'dosbatch', 'bat': 'dosbatch', 'cmd': 'dosbatch', 'gitignore': 'gitignore',
  'jsx': 'javascriptreact', 'tsx': 'typescriptreact', 'text': '', 'txt': '',
  'plain': '', 'plaintext': '', 'none': '', 'output': '',
}

# The letter for a highlight group, others have no color.
const LETTERS = {
  Comment: 'c', Constant: 'n', String: 's', Identifier: 'i', Function: 'f',
  Statement: 'k', PreProc: 'p', Type: 't', Special: 'x', Todo: 'd',
  Underlined: 'u', Title: 'h', Added: 'a', Removed: 'r', Changed: 'g',
  Directory: 'f',
}

var start = reltime()
var letters: dict<string> = {}	# of a syntax ID

def Paint(language: string, code: list<string>): list<string>
  silent! enew!
  setline(1, code)
  SetSyntax(language)
  if &syntax == ''
    return repeat([''], len(code))
  endif
  var out: list<string> = []
  for lnum in range(1, line('$'))
    if lnum % 50 == 0 && reltimefloat(reltime(start)) > SECONDS
      break
    endif
    var text = getline(lnum)
    var line: list<string> = []
    var from = 0
    var was = ''
    for col in range(1, min([len(text), &synmaxcol]))
      var id = synID(lnum, col, 1)
      if !has_key(letters, id)
        letters[id] = get(LETTERS, synIDattr(synIDtrans(id), 'name'), '')
      endif
      if letters[id] != was
        if col - 1 > from
          add(line, strutf16len(strpart(text, from, col - 1 - from)) .. was)
        endif
        from = col - 1
        was = letters[id]
      endif
    endfor
    if was != ''
      add(line, strutf16len(strpart(text, from, &synmaxcol - from)) .. was)
    endif
    add(out, join(line))
  endfor
  return out + repeat([''], len(code) - len(out))
enddef

def SetSyntax(language: string)
  var name = tolower(language)
  name = get(LANGUAGES, name, name)
  # It comes from a document: only what can be the name of a file.
  if name !~ '^[a-z0-9_]\+$'
    return
  endif
  if filereadable($VIMRUNTIME .. '/syntax/' .. name .. '.vim')
    &l:syntax = name
    return
  endif
  silent! execute 'file /avim-preview/code.' .. name
  silent! filetype detect
  &l:syntax = &filetype
enddef

try
  filetype on
  syntax enable
  # These have a color of their own here.
  highlight! link String NONE
  highlight! link Function NONE
  highlight! link Added NONE
  highlight! link Removed NONE
  highlight! link Changed NONE
  var lines = readfile($AVIM_PAINT_FILE)
  var at = 0
  while at < len(lines)
    var head = split(lines[at], '\t', true)
    var count = str2nr(get(head, 1, '0'))
    var out = repeat([''], count)
    if count > 0 && reltimefloat(reltime(start)) < SECONDS
      # One that goes wrong does not take the colors from the others.
      try
        out = Paint(head[0], lines[at + 1 : at + count])
      catch
      endtry
      writefile(out, OUT, 'a')
    elseif count > 0
      break
    endif
    at += count + 1
  endwhile
finally
  qall!
endtry
