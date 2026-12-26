README.txt for aVim ("Agentic Vim") version 0.1.0, a fork of Vim 9.2.1514.


WHAT IS aVIM?

aVim is a fork of Vim for those who take an AI-first approach to programming.

If you:

1. Code primarily with AI,
2. Almost always only check the diffs,
3. Need a better way to handle multiple agentic sessions and worktrees,

Welcome home.  aVim is made for you.

Our goal is a modern visual experience without the complications of different
setups, configurations and third-party dependencies.  Everything is built in
and works out of the box.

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

The Diff Explorer lists what changed.  The Main Panel runs your agent (Claude,
Copilot or any command) in its first tab and opens files, with their changes
shown inline, in the other tabs.  The Built-In Terminal is below.  The panels
are always visible and cannot be closed.  The bottom right corner shows the
mode: Standard Mode in green, Input Mode in red and Select Mode in blue.


SHORTCUTS

What aVim adds to Vim, in Standard Mode (everything but Insert mode).  All
other Vim keys are unchanged.

    Tab / Shift+Tab         next panel / next Main Panel tab
    Space d f t m           go to the Diff Explorer, File Explorer, Terminal,
                            Main Panel
    Space c, Ctrl+Shift+C   open the Commit Dialog
    Space s, :search {text} search for a literal substring in project file
                            contents
    Space o, :fsearch {name} search for a literal substring in project
                            filenames
    Ctrl+], Ctrl+Esc,       in a terminal panel: leave the job, so the keys
    Shift+Esc               above work again
    Esc                     in the Built-In Terminal: leave typing
    Space n                 open a new empty file, "Untitled"
    Space Del               in the File Explorer: delete a file, asks first
                            (macOS: also Space Backspace)
    Space x                 close the file tab that is shown, asks about
                            unsaved changes
    Space q                 quit aVim, asks first
    Shift+Arrows            jump to the next or previous change in a file
    Enter / Space, l / h    in an explorer: open / close a directory, open a
                            file

Some terminals send Ctrl+Shift+C as Ctrl+C and Ctrl+Esc or Shift+Esc as Esc;
the other keys always work.  To use keys of your own see "g:avim_commit_key"
and "g:avim_leave_key" in ":help avim".


SETTINGS  (in your ~/.vimrc)

    g:avim_harness      command to run in the Agent tab, skips the question
    g:avim_commit_key   extra key(s) that open the Commit Dialog
    g:avim_leave_key    extra key(s) that leave the job in a terminal panel
    g:avim_icons        'plain' for markers that work in any font


BUILDING

    cd src
    ./configure --with-features=huge --enable-terminal --disable-gui --without-x
    make
    VIMRUNTIME=../runtime ./avim

See "src/INSTALL" to install, and ":help avim" for everything else.


CREDITS

aVim is maintained by Luiz Parente.  The editor underneath is Vim, created by
Bram Moolenaar and the Vim contributors.  Vim is Charityware, see
"runtime/doc/uganda.txt".
