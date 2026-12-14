README.txt para o aVim ("Agentic Vim"), versão 0.1.0, um fork do Vim 9.2.1514.


O QUE É O aVIM?

O aVim é um fork do Vim para quem adota uma abordagem de programação que
prioriza a IA.

Se você:

1. Programa principalmente com IA,
2. Quase sempre só confere os diffs,
3. Precisa de uma forma melhor de lidar com várias sessões de agentes e
   worktrees,

Bem-vindo ao seu lar.  O aVim foi feito para você.

Nosso objetivo é uma experiência visual moderna, sem as complicações de
diferentes instalações, configurações e dependências de terceiros.  Tudo é
integrado e funciona logo de cara.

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

O Diff Explorer lista o que mudou.  O Main Panel executa o seu agente (Claude,
Copilot ou qualquer comando) na primeira aba e abre arquivos, com as mudanças
mostradas no próprio texto, nas outras abas.  O Built-In Terminal fica abaixo.
Os painéis estão sempre visíveis e não podem ser fechados.
O canto inferior direito mostra o modo: Standard Mode em verde, Input Mode em
vermelho e Select Mode em azul.


ATALHOS

O que o aVim acrescenta ao Vim, no Modo Padrão (tudo menos o modo Inserir).
Todas as outras teclas do Vim permanecem iguais.

    Tab / Shift+Tab         próximo painel / próxima aba do Main Panel
    Space d f t m           ir ao Diff Explorer, File Explorer, Terminal,
                            Main Panel
    Space c, Ctrl+Shift+C   abrir o Commit Dialog
    Ctrl+], Ctrl+Esc,       em um painel de terminal: sair do job, para que as
    Shift+Esc               teclas acima voltem a funcionar
    Esc                     no Built-In Terminal: parar de digitar
    X                       fechar a aba do arquivo mostrado
    Shift+Setas             ir à próxima ou anterior mudança em um arquivo
    Enter / Space, l / h    em um explorer: abrir / fechar um diretório, abrir
                            um arquivo

Alguns terminais enviam Ctrl+Shift+C como Ctrl+C e Ctrl/Shift+Esc como Esc; as
outras teclas sempre funcionam.  Para usar teclas próprias veja
"g:avim_commit_key" e "g:avim_leave_key" em ":help avim".


CONFIGURAÇÕES  (no seu ~/.vimrc)

    g:avim_harness      comando a executar na aba Agent, dispensa a pergunta
    g:avim_commit_key   teclas extras que abrem o Commit Dialog
    g:avim_leave_key    teclas extras que saem do job em um painel de terminal
    g:avim_icons        'plain' para marcadores que funcionam em qualquer fonte


COMPILAR

    cd src
    ./configure --with-features=huge --enable-terminal --disable-gui --without-x
    make
    VIMRUNTIME=../runtime ./avim

Veja "src/INSTALL" para instalar e ":help avim" para todo o resto.


CRÉDITOS

O aVim é mantido por Luiz Parente.  O editor por baixo é o Vim, criado por Bram
Moolenaar e pelos colaboradores do Vim.  O Vim é Charityware, veja
"runtime/doc/uganda.txt".
