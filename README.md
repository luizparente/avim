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
| `Space` `d` `f` `m`           | go to the Diff Explorer, File Explorer, Main Panel               |
| `Space` `t`                   | hide or show the Built-In Terminal, its shell keeps running      |
| ``Ctrl+` ``                   | type in the Built-In Terminal, shows it when it is hidden; also while typing in the agent or a file. While typing in the terminal: hide it and go to the agent |
| `Space` `c` or `Ctrl+Shift+C` | open the Commit Dialog                                           |
| `Space` `l` or `:lookup {text}` | look up a literal substring in project file contents              |
| `Space` `o` or `:fsearch {name}` | search for a literal substring in project filenames               |
| `Ctrl+]`, `Ctrl+Esc` or `Shift+Esc` | in a terminal panel: leave the job, so the keys above work again |
| `Esc`                         | in the Built-In Terminal: leave typing                           |
| `:newsession`                 | name a new session and start it, see [Sessions](#sessions)       |
| `:closesession`               | close this session and remove its worktree, asks first           |
| `Space` `w`                   | go to the Session Explorer, `Enter` switches to a session        |
| `[` `w` / `]` `w`             | show the previous / next session                                 |
| `Space` `a`                   | show the next session whose agent stopped and needs a look       |
| `Space` `n`                   | open a new empty file, "Untitled"                                |
| `Space` `r`                   | in the File Explorer: rename a file or directory where its name is |
| `Space` `Del`                 | in the File Explorer: delete a file or directory, asks first (macOS: also `Space` `Backspace`) |
| `Space` `p` or `:preview`     | show a Markdown, Mermaid or HTML file in your browser, see [Preview](#preview) |
| `Space` `s`                   | save the file, asks for a name when it is "Untitled"             |
| `Space` `x`                   | close the file tab that is shown, asks about unsaved changes     |
| `Space` `q`                   | quit aVim, asks first; sessions can be kept for later            |
| `:startserver`                | use the sessions from your phone, see [Your phone](#your-phone)  |
| `:settings`                   | choose the harness, explorer and terminal that aVim starts with  |
| `Shift+Arrows`                | jump to the next or previous change in a file                    |
| `u`                           | on a change in a file: undo it, asks first (elsewhere: Vim's undo) |
| `Space` `r`                   | on a line of a file: write a comment for the agent, or change it; send all of them at once |
| `Enter` / `Space`, `l` / `h`  | in an explorer: open / close a directory, open a file            |

Some terminals send `Ctrl+Shift+C` as `Ctrl+C`, and `Ctrl+Esc` or `Shift+Esc`
as `Esc`; the other keys of the rows above always work, except that some send
``Ctrl+` `` as `Ctrl+Space`, then it works in Normal and Visual mode only.  To use keys of your own, see below.

## Sessions

Run a session for each task. Each one is an aVim of its own, with its own panels,
agent and terminal, in its own git worktree on its own branch. The others keep
working while you look at one of them.

`:newsession` asks for a name, which is also the name of the new branch. The
**Session Explorer** (`Space` `w`) lists the running sessions, with the lines each
one added and deleted and what its agent does: `»` it works, `●` it stopped and
needs a look, `○` no agent runs. `Space` `a` goes to the next one that needs a look.

`:closesession` removes the worktree and the branch of the session, after asking.
Session 1 is the directory you started in, and is never removed. When you quit
with `Space` `q`, the sessions are kept for later unless you uncheck that. The next
time aVim starts there it offers to restore them, also after a crash.

## Your phone

`:startserver` shows a QR code. Scan it with a phone in the same network, and its
browser shows your sessions: read what the agents say, answer them, look at the
diffs and the files, start or close a session, and choose the model, the agent or
a skill. The agents keep working on your computer, which waits until you press
"Close remote session and continue locally". Then all you did is there.

The server runs only while you use it, needs nothing installed, and encrypts all
that is said with a key that is in the code. Linux and macOS. See `:help avim-server`.

## Preview

Press `Space` `p` in a Markdown, Mermaid or HTML file, or on one in an explorer. It
opens in your browser, Markdown as it looks on GitHub with its diagrams, and is updated
each time the file is saved, by you or by your agent. For an HTML page that goes for its
styles, scripts and images too. The next file you preview is shown in the
same tab.

A small server does this. Only your computer can connect to it, and it stops after
you close the tab. Linux and macOS. See `:help avim-preview`.

## Settings

Put them in `~/.avimrc`, the settings file of aVim. The installer makes it, and
never changes one that is there. If you had a `~/.vimrc`, the new file loads it;
remove those lines to keep aVim apart from Vim. When there is no `~/.avimrc`, aVim
reads `~/.vimrc` like Vim does, and makes the file.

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
| `g:avim_termguicolors` | `'on'` or `'off'` for 24-bit colors; `'auto'`, the default, detects them |

## Quick install

Linux and macOS:

```
curl -fsSL https://raw.githubusercontent.com/luizparente/avim/master/scripts/quick_install/quick_install.sh | bash
```

This downloads aVim, installs the build tools when they are missing (on Linux
it asks for `sudo` for that, on macOS it installs the Command Line Tools, not
the full Xcode), builds aVim from source and installs it in `~/.avim`. It sets
`AVIM_HOME`, adds aVim to your `PATH` and makes `~/.avimrc` for your settings, so
open a new terminal and type `avim`. A progress bar shows how far it is.

To update later, type `:updatefromsource` (`:ufs`) in aVim and press `Y`.
It builds the newest source of the master branch, installs it over the old one
(the old one is kept when that fails) and starts aVim again with your files.

Already have the source? Run `scripts/install/install.sh` for the same thing from
your copy. To remove aVim and its environment variables, run
`scripts/uninstall/uninstall.sh`. The build tools stay installed.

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

Diagrams in the preview are drawn by [Mermaid](https://github.com/mermaid-js/mermaid),
which comes with aVim under the [MIT license](runtime/autoload/avim/preview/mermaid-LICENSE.txt).
