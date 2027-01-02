vim9script

# aVim: the colors of a file for the web page of ":startserver"
#
# Maintainer:	Luiz Parente
# Last Change:	2027 Jan 02
#
# The server runs this in a Vim of its own, without a terminal:
#
#	avim -u NONE -i NONE -n -N -es -S paint.vim
#
# $AVIM_PAINT_FILE is the file to read and $AVIM_PAINT_NAME its name in the
# project.  Each line that is written is for one line of the file: how many
# UTF-16 units it has, which is how JavaScript counts, and then how many of them
# have which color, "4 7a 3" is a line of 7 in color "a" and 3 without one.  The
# last line is "=" and the colors, a "b" after it is for bold.

set nomodeline noswapfile encoding=utf-8 synmaxcol=1000
# Nothing of the user is run here.
&runtimepath = $VIMRUNTIME
&packpath = ''

const OUT = '/dev/stdout'
const LINES = 20000
const SECONDS = 6.0

def Paint()
  var start = reltime()
  var letters: dict<string> = {}	# of a syntax ID
  var colors: list<string> = []
  var out: list<string> = []
  for lnum in range(1, line('$'))
    var text = getline(lnum)
    var end = min([len(text), &synmaxcol])
    var line = ''
    var from = 1
    var was = ''
    for col in range(1, end)
      var id = synID(lnum, col, 1)
      if !has_key(letters, id)
        letters[id] = Letter(id, colors)
      endif
      if letters[id] != was
        if col > from
          line ..= ' ' .. strutf16len(strpart(text, from - 1, col - from)) .. was
        endif
        from = col
        was = letters[id]
      endif
    endfor
    if was != ''
      line ..= ' ' .. strutf16len(strpart(text, from - 1, end - from + 1)) .. was
    endif
    add(out, strutf16len(text) .. line)
    if lnum % 100 == 0 && reltimefloat(reltime(start)) > SECONDS
      break
    endif
  endfor
  writefile(out + ['=' .. join(colors, ' ')], OUT, 'a')
enddef

# The letter for the color of a syntax ID, '' for the color of plain text.
def Letter(id: number, colors: list<string>): string
  var real = synIDtrans(id)
  var color = synIDattr(real, 'fg#', 'gui')
  if id == 0 || color !~ '^#\x\{6}$'
    return ''
  endif
  color ..= synIDattr(real, 'bold', 'gui') == '1' ? 'b' : ''
  var at = index(colors, color)
  if at < 0
    if len(colors) == 26
      return ''
    endif
    add(colors, color)
    at = len(colors) - 1
  endif
  return nr2char(97 + at)
enddef

try
  filetype on
  syntax enable
  avim#colors#Define()
  # Only the name counts here, it is not read.
  execute 'silent! file ' .. fnameescape('/avim-paint/' .. $AVIM_PAINT_NAME)
  setline(1, readfile($AVIM_PAINT_FILE, '', LINES))
  silent! filetype detect
  Paint()
finally
  qall!
endtry
