aVim ("Agentic Vim") 的 README.txt，0.1.0 版，Vim 9.2.1514 的分支。


什么是 aVIM？

aVim 是 Vim 的一个分支，面向以 AI 优先的方式编程的人。

如果你：

1. 主要借助 AI 编写代码，
2. 几乎只检查 diff，
3. 需要更好的方式来管理多个智能体会话和 worktree，

欢迎回家。aVim 就是为你打造的。

我们的目标是提供现代的可视化体验，而无需面对各种安装、配置和第三方依赖带来的
麻烦。一切都已内置，开箱即用。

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

Diff Explorer 列出发生了变化的文件。Main Panel 在第一个标签页中运行你的智能体
（Claude、Copilot 或任意命令），在其他标签页中打开文件，并在文本中直接显示改动。
下方是 Built-In Terminal。面板始终可见，且不能关闭。
右下角显示当前模式：Standard Mode 为绿色，Input Mode 为红色，Select Mode 为
蓝色。


快捷键

在标准模式（除插入模式外）下，aVim 为 Vim 增加的按键。其他所有 Vim 按键保持
不变。

    Tab / Shift+Tab         下一个面板 / Main Panel 的下一个标签页
    Space d f t m           跳转到 Diff Explorer、File Explorer、Terminal、
                            Main Panel
    Space c, Ctrl+Shift+C   打开 Commit Dialog
    Ctrl+], Ctrl+Esc,       在终端面板中：离开作业，使上面的按键重新可用
    Shift+Esc
    Esc                     在 Built-In Terminal 中：停止输入
    X                       关闭当前显示文件的标签页
    Shift+方向键            跳转到文件中的下一处或上一处改动
    Enter / Space, l / h    在资源管理器中：打开 / 关闭目录，打开文件

某些终端会把 Ctrl+Shift+C 发送为 Ctrl+C，把 Ctrl/Shift+Esc 发送为 Esc；其他按键始终
可用。若要使用自己的按键，请参阅 ":help avim" 中的 "g:avim_commit_key" 和
"g:avim_leave_key"。


设置  （写在你的 ~/.vimrc 中）

    g:avim_harness      在 Agent 标签页中运行的命令，跳过询问
    g:avim_commit_key   额外的按键，用于打开 Commit Dialog
    g:avim_leave_key    额外的按键，用于在终端面板中离开作业
    g:avim_icons        'plain'：使用在任何字体下都可用的标记


构建

    cd src
    ./configure --with-features=huge --enable-terminal --disable-gui --without-x
    make
    VIMRUNTIME=../runtime ./avim

安装请参阅 "src/INSTALL"，其余内容请参阅 ":help avim"。


致谢

aVim 由 Luiz Parente 维护。底层的编辑器是 Vim，由 Bram Moolenaar 和 Vim 贡献者
创建。Vim 是慈善软件 (Charityware)，请参阅 "runtime/doc/uganda.txt"。
