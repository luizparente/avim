aVim ("Agentic Vim") 用 README.txt: バージョン 0.1.0、Vim 9.2.1514 のフォーク


aVIM とは？

aVim は、AI を最優先にしてプログラミングに取り組む人のための Vim のフォーク
です。

もしあなたが:

1. 主に AI でコードを書き、
2. ほとんどの場合、diff だけを確認し、
3. 複数のエージェントセッションや worktree をより良く扱う方法を必要としている

なら、おかえりなさい。aVim はあなたのために作られました。

私たちの目標は、さまざまなセットアップや設定、サードパーティ製の依存関係とい
った煩わしさのない、モダンなビジュアル体験を提供することです。すべてが組み込
まれており、そのまま使えます。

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

Diff Explorer は変更されたファイルを一覧表示します。Main Panel は最初のタブで
エージェント (Claude、Copilot、または任意のコマンド) を実行し、他のタブでは変
更箇所をテキスト内に表示しながらファイルを開きます。下には Built-In Terminal
があります。パネルは常に表示されており、閉じることはできません。
右下隅には現在のモードが表示されます: Standard Mode は緑、Input Mode は赤、
Select Mode は青です。


ショートカット

標準モード (挿入モード以外) で aVim が Vim に追加するものです。それ以外の Vim
のキーは変わりません。

    Tab / Shift+Tab         次のパネル / Main Panel の次のタブ
    Space d f t m           Diff Explorer、File Explorer、Terminal、Main Panel
                            へ移動
    Space c, Ctrl+Shift+C   Commit Dialog を開く
    Ctrl+], Ctrl+Esc,       ターミナルパネルで: ジョブから抜け、上のキーが再び
    Shift+Esc               使えるようにする
    Esc                     Built-In Terminal で: 入力をやめる
    X                       表示中のファイルのタブを閉じる
    Shift+矢印キー          ファイル内の次または前の変更へ移動
    Enter / Space, l / h    エクスプローラで: ディレクトリを開く / 閉じる、
                            ファイルを開く

一部のターミナルは Ctrl+Shift+C を Ctrl+C として、Ctrl/Shift+Esc を Esc として送信
します。それ以外のキーは常に動作します。独自のキーを使うには ":help avim" の
"g:avim_commit_key" と "g:avim_leave_key" を参照してください。


設定  (~/.vimrc に記述)

    g:avim_harness      Agent タブで実行するコマンド。質問を省略します
    g:avim_commit_key   Commit Dialog を開く追加のキー
    g:avim_leave_key    ターミナルパネルでジョブから抜ける追加のキー
    g:avim_icons        'plain' でどのフォントでも使えるマーカーにします


ビルド

    cd src
    ./configure --with-features=huge --enable-terminal --disable-gui --without-x
    make
    VIMRUNTIME=../runtime ./avim

インストールは "src/INSTALL"、その他すべては ":help avim" を参照してください。


クレジット

aVim は Luiz Parente がメンテナンスしています。基盤となるエディタは Vim で、
Bram Moolenaar と Vim のコントリビュータによって作られました。Vim はチャリ
ティウェアです。"runtime/doc/uganda.txt" を参照してください。
