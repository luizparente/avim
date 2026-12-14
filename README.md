# aVim

**aVim** ("Agentic Vim") is an AI-first editor.  It is a fork of
[Vim](https://github.com/vim/vim), and it is open about that: the editing
engine, the key bindings, the scripting languages and the runtime files are
Vim's.  What aVim adds is a window layout made for working next to an AI
coding agent.  Credit for the editor itself belongs to Bram Moolenaar and the
Vim contributors, see [`runtime/doc/uganda.txt`](runtime/doc/uganda.txt).

aVim is maintained by Luiz Parente.

## The aVim layout

```
+------------------------------------------+
| aVim                                     |   green ribbon
+--------------+---------------------------+
|              | Agent | file1 | file2     |   Main Panel tabs
|    Diff      +---------------------------+
|   Explorer   |        Main Panel         |
|              +---------------------------+
|              |    Built-In Terminal      |
|  * branch    |                           |
+--------------+---------------------------+
```

* **Diff Explorer** (left): the files `git` reports as changed, in a tree with
  the directories closed.  A directory shows by its icon and the color of its
  name.  The checked out branch is at the bottom.  The line with the cursor
  lights up in the green of the ribbon.
  `<CR>` or `<Space>` opens a directory or opens a file in a new Main Panel
  tab.
* **File Explorer**: the same tree for all the files, in the same place.
  `<Space>e` shows it, `<Space>d` shows the Diff Explorer again.
* **Main Panel**: the first tab is the **Agent**, a terminal for your AI
  harness (for now it starts your shell).  Files open in the other tabs, with
  line numbers and with the changes since `HEAD` shown inline in red and green,
  like on GitHub.
* **Built-In Terminal** (bottom).
* The panels are always visible and cannot be closed.

In Standard Mode (everything but Insert mode):

| Key | Action |
| --- | --- |
| `<Tab>` | next panel |
| `<S-Tab>` | next Main Panel tab |
| `X` (Shift+x) | close the file that is shown (in a file, instead of deleting a character) |
| `<Space>d` `<Space>e` `<Space>t` `<Space>m` | go to the Diff Explorer, the File Explorer, the Terminal, the Main Panel |
| `<Esc>` in the Terminal | leave typing, back to the keys above |
| `l` `h` (or `<Right>` `<Left>`) in an explorer | open, close a directory |
| `<S-Down>` `<S-Right>` | next change in the file |
| `<S-Up>` `<S-Left>` | previous change in the file |

All other Vim keys are unchanged.  See `:help avim` for the details.

## Building and running

```
cd src
./configure --with-features=huge --enable-terminal --disable-gui --without-x
make
VIMRUNTIME=../runtime ./avim
```

The executable is called `avim` (`aview`, `aex` and `avimdiff` for the other
modes).  `make install` installs `avim`, its man page and the runtime files
under `.../share/avim`.  See [`src/INSTALL`](./src/INSTALL) for more.

The icons in the explorers are Nerd Font icons, so use a
[Nerd Font](https://www.nerdfonts.com) in your terminal, or put
`let g:avim_icons = 'plain'` in your `~/.vimrc` for markers that work in any
font.

Settings that can be given in the environment: `$AVIMRUNTIME`, `$AVIM` and
`$AVIMINIT` are used before Vim's `$VIMRUNTIME`, `$VIM` and `$VIMINIT`, which
keep working.  Your `~/.vimrc` and `~/.vim` are read, as in Vim.

## What is Vim?

_(From the upstream Vim README, this is still what the editor underneath is.)_

Vim is a greatly improved version of the good old UNIX editor
[Vi](https://en.wikipedia.org/wiki/Vi_%28text_editor%29).  Many new
features have been added: multi-level undo, syntax highlighting, command line
history, on-line help, spell checking, filename completion, block operations,
script language, etc.  There is also a Graphical User Interface (GUI)
available.  Still, Vi compatibility is maintained, those who have Vi "in the
fingers" will feel at home.
See [`runtime/doc/vi_diff.txt`](runtime/doc/vi_diff.txt) for differences with
Vi.

This editor is very useful for editing programs and other plain text files.
All commands are given with normal keyboard characters, so those who can type
with ten fingers can work very fast.  Additionally, function keys can be
mapped to commands by the user, and the mouse can be used.

Vim also aims to provide a (mostly) POSIX-compatible vi implementation, when
compiled with a minimal feature set (typically called vim.tiny), which is used
by many Linux distributions as the default vi editor.

Vim runs under MS-Windows (7, 8, 10, 11), macOS, Haiku, VMS and almost all
flavours of UNIX.  Porting to other systems should not be very difficult.
Older versions of Vim run on MS-DOS, MS-Windows 95/98/Me/NT/2000/XP/Vista,
Amiga DOS, Atari MiNT, BeOS, RISC OS and OS/2.  These are no longer maintained.

For Vim9 script see [README_VIM9](README_VIM9.md).

## Compiling

If you obtained a binary distribution you don't need to compile Vim.  If you
obtained a source distribution, all the stuff for compiling Vim is in the
[`src`](./src/) directory.  See [`src/INSTALL`](./src/INSTALL) for instructions.

## Installation

See one of these files for system-specific instructions.  Either in the
[READMEdir directory](./READMEdir/) (in the repository) or
the top directory (if you unpack an archive):

```
README_ami.txt		Amiga
README_unix.txt		Unix
README_dos.txt		MS-DOS and MS-Windows
README_mac.txt		Macintosh
README_haiku.txt	Haiku
README_vms.txt		VMS
```

There are other `README_*.txt` files, depending on the distribution you used.

## Documentation

The Vim tutor is a one hour training course for beginners.  Often it can be
started as `vimtutor`.  See `:help tutor` for more information.

The best is to use `:help` in Vim.  If you don't have an executable yet, read
[`runtime/doc/help.txt`](./runtime/doc/help.txt).
It contains pointers to the other documentation files.
The User Manual reads like a book and is recommended to learn to use
Vim.  See `:help user-manual`.

## Copying

Vim is Charityware.  You can use and copy it as much as you like, but you are
encouraged to make a donation to help orphans in Uganda.  Please read the file
[`runtime/doc/uganda.txt`](./runtime/doc/uganda.txt)
for details (do `:help uganda` inside Vim).

Summary of the license: There are no restrictions on using or distributing an
unmodified copy of Vim.  Parts of Vim may also be distributed, but the license
text must always be included.  For modified versions, a few restrictions apply.
The license is GPL compatible, you may compile Vim with GPL libraries and
distribute it.

## Sponsoring

Fixing bugs and adding new features takes a lot of time and effort.  To show
your appreciation for the work and motivate developers to continue working on
Vim please send a donation.

The money you donated will be mainly used to help children in Uganda.  See
[`runtime/doc/uganda.txt`](./runtime/doc/uganda.txt).  But at the same time
donations increase the development team motivation to keep working on Vim!

For the most recent information about sponsoring look on the Vim web site:
	https://www.vim.org/sponsor/

## Contributing

If you would like to help make Vim better, see the
[CONTRIBUTING.md](./CONTRIBUTING.md) file.

## Information

If you are on macOS, you can use [MacVim](https://macvim.org).

The latest news about Vim can be found on the Vim home page:
	https://www.vim.org/

If you have problems, have a look at the Vim documentation or tips:
	https://www.vim.org/docs.php
	https://vim.fandom.com/wiki/Vim_Tips_Wiki

If you still have problems or any other questions, use one of the mailing
lists to discuss them with Vim users and developers:
	https://www.vim.org/maillist.php

If nothing else works, report bugs directly to the vim-dev mailing list:
	`<vim-dev@vim.org>`

## Main author

Most of Vim was created by Bram Moolenaar `<Bram@vim.org>`
[Bram-Moolenaar](https://vimhelp.org/version9.txt.html#Bram-Moolenaar)

Send any other comments, patches, flowers and suggestions to the vim-dev mailing list:
	`<vim-dev@vim.org>`

This is `README.md` for version 9.2 of Vim: Vi IMproved.
