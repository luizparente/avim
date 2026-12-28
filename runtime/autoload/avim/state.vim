vim9script

# aVim: what a session needs to come back: the files that were open.
#
# Maintainer:	Luiz Parente
# Last Change:	2026 Dec 27
#
# The parent gives each session a file for this, next to its worktree.  It is
# written when something changed, so that it is there also after a crash.

var written = ''
var written_to = ''

export def Read(path: string): dict<any>
  if path == '' || !filereadable(path)
    return {}
  endif
  try
    var data = json_decode(join(readfile(path), "\n"))
    if type(data) == v:t_dict && type(get(data, 'tabs', [])) == v:t_list
      return data
    endif
  catch
  endtry
  return {}
enddef

# Write "data" to "path", all of it or nothing.  Only in a directory that is
# there.
export def Write(path: string, data: dict<any>)
  if path == '' || empty(data) || !isdirectory(fnamemodify(path, ':h'))
    return
  endif
  var text = json_encode(data)
  if text == written && path == written_to && filereadable(path)
    return
  endif
  if writefile([text], path .. '.tmp', 's') == 0
        && rename(path .. '.tmp', path) == 0
    written = text
    written_to = path
  endif
enddef

export def Save()
  var path = avim#session#StatePath()
  if path != ''
    Write(path, avim#Snapshot())
  endif
enddef
