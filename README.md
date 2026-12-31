<p align="center">
  <img src="docs/img/logo.png" alt="aVim" width="180">
</p>

# aVim - Agentic Vim

A fork of [Vim](https://github.com/vim/vim) for those who take
an AI-first approach to programming.

**Version 0.1.0**, based on Vim 9.2.1514.

If you:

1. Code primarily with AI,
2. Almost always only check the diffs,
3. Need a better way to handle multiple agentic sessions and worktrees,

**Welcome home. aVim is made for you.**

Our goal is a modern visual experience without the complications of different
setups, configurations and third-party dependencies. Everything is built in
and works out of the box.

```
+------------------------------------------+
| aVim                                     |
+--------------+---------------------------+
|              | Agent | file1 | file2     |
|    Diff      +---------------------------+
|   Explorer   |        Main Panel         |
|              +---------------------------+
|              |    Built-In Terminal      |
|  * branch    |                           |
+--------------+---------------------------+
```

The **Diff Explorer** lists what changed, and the **File Explorer**, in the same place
(`Space` `f`), browses every file.  The **Main Panel** runs your agent
(Claude, Copilot or any command) in its first tab and opens files, with their
changes shown inline, in the other tabs. The **Built-In Terminal** is below.
The panels cannot be closed.  The bottom right corner
shows the mode: **Standard Mode** in green, **Input Mode** in red and
**Select Mode** in blue.

## Shortcuts

What aVim adds to Vim, in Standard Mode (everything but Insert mode). All
other Vim keys are unchanged.

| Key                           | Action                                                           |
| ----------------------------- | ---------------------------------------------------------------- |
| `Tab` / `Shift+Tab`           | next panel / next Main Panel tab                                 |
| `Space` `d` `f` `t` `m`       | go to the Diff Explorer, File Explorer, Terminal, Main Panel     |
| ``Ctrl+` ``                   | type in the Built-In Terminal, shows it when it is hidden; also while typing in the agent or a file. While typing in the terminal: hide it and go to the agent |
| `Space` `c` or `Ctrl+Shift+C` | open the Commit Dialog                                           |
| `Space` `l` or `:lookup {text}` | look up a literal substring in project file contents              |
| `Space` `o` or `:fsearch {name}` | search for a literal substring in project filenames               |
| `Ctrl+]`, `Ctrl+Esc` or `Shift+Esc` | in a terminal panel: leave the job, so the keys above work again |
| `Esc`                         | in the Built-In Terminal: leave typing                           |
| `Space` `a`                   | show the next session whose agent stopped and needs a look       |
| `Space` `n`                   | open a new empty file, "Untitled"                                |
| `Space` `Del`                 | in the File Explorer: delete a file or directory, asks first (macOS: also `Space` `Backspace`) |
| `Space` `s`                   | save the file, asks for a name when it is "Untitled"             |
| `Space` `x`                   | close the file tab that is shown, asks about unsaved changes     |
| `Space` `q`                   | quit aVim, asks first                                            |
| `:settings`                   | choose the harness, explorer and terminal that aVim starts with  |
| `Shift+Arrows`                | jump to the next or previous change in a file                    |
| `u`                           | on a change in a file: undo it, asks first (elsewhere: Vim's undo) |
| `Space` `r`                   | on a line of a file: write a comment for the agent, or change it; send all of them at once |
| `Enter` / `Space`, `l` / `h`  | in an explorer: open / close a directory, open a file            |

Some terminals send `Ctrl+Shift+C` as `Ctrl+C`, and `Ctrl+Esc` or `Shift+Esc`
as `Esc`; the other keys of the rows above always work, except that some send
``Ctrl+` `` as `Ctrl+Space`, then it works in Normal and Visual mode only.  To use keys of your own, see below.

## Settings

Put them in `~/.avimrc`, the settings file of aVim (the same name on Windows, in
your home folder). The installer makes it, and never changes one that is there.
If you had a `~/.vimrc`, the new file loads it; remove those lines to keep aVim
apart from Vim. When there is no `~/.avimrc`, aVim reads `~/.vimrc` like Vim does,
and makes the file.

Type `:settings` to choose what aVim starts with: the harness, which explorer is
shown, and whether the terminal is. It writes the first three of these for you.

| Setting             | Effect                                                                  |
| ------------------- | ----------------------------------------------------------------------- |
| `g:avim_harness`    | command to run in the Agent tab, skips the question                     |
| `g:avim_explorer`   | `'diff'` or `'files'`, the explorer that is shown at startup            |
| `g:avim_terminal`   | `'visible'` or `'hidden'`, the Built-In Terminal at startup             |
| `g:avim_commit_key` | extra key(s) that open the Commit Dialog                                |
| `g:avim_leave_key`  | extra key(s) that leave the job in a terminal panel                     |
| `g:avim_icons`      | `'plain'` for markers that work in any font, instead of Nerd Font icons |

## Quick install

Linux and macOS:

```
curl -fsSL https://raw.githubusercontent.com/luizparente/avim/master/scripts/quick_install/quick_install.sh | bash
```

Windows, in PowerShell (experimental):

```
irm https://raw.githubusercontent.com/luizparente/avim/master/scripts/quick_install/quick_install.ps1 | iex
```

This downloads aVim, installs the build tools when they are missing (on Linux
it asks for `sudo` for that, on macOS it installs the Command Line Tools, not
the full Xcode), builds aVim from source and installs it in `~/.avim`
(`%LOCALAPPDATA%\avim` on Windows). It sets `AVIM_HOME`, adds aVim to your
`PATH` and makes `~/.avimrc` for your settings, so open a new terminal and type
`avim`. A progress bar shows how far it is. The scripts detect your system (the Linux package manager, macOS, or a
Windows shell such as Git Bash) and adapt.

To update later, type `:updatefromsource` (`:ufs`) in aVim and press `Y`.
It builds the newest source of the master branch, installs it over the old one
(the old one is kept when that fails) and starts aVim again with your files.
Linux and macOS only.

Already have the source? Run `scripts/install/install.sh` (or
`scripts\install\install.ps1`) for the same thing from your copy. To remove
aVim and its environment variables, run `scripts/uninstall/uninstall.sh` (or
`scripts\uninstall\uninstall.ps1`). The build tools stay installed.

## Building

```
cd src
./configure --with-features=huge --enable-terminal --disable-gui --without-x
make
VIMRUNTIME=../runtime ./avim
```

See `:help avim` for everything else, and [`src/INSTALL`](./src/INSTALL) to
install.

## Credits

aVim is maintained by Luiz Parente. The editor underneath is Vim, created by
Bram Moolenaar and the Vim contributors. Vim is Charityware, see
[`runtime/doc/uganda.txt`](runtime/doc/uganda.txt).
