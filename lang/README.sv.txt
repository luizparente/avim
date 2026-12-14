README.txt för aVim ("Agentic Vim"), version 0.1.0, en fork av Vim 9.2.1514.


VAD ÄR aVIM?

aVim är en fork av Vim för dig som programmerar med AI i första hand.

Om du:

1. Kodar huvudsakligen med AI,
2. Nästan alltid bara granskar diffarna,
3. Behöver ett bättre sätt att hantera flera agentsessioner och worktrees,

Välkommen hem.  aVim är gjort för dig.

Vårt mål är en modern visuell upplevelse utan krångel med olika uppsättningar,
konfigurationer och tredjepartsberoenden.  Allt är inbyggt och fungerar direkt.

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

Diff Explorer listar vad som har ändrats.  Main Panel kör din agent (Claude,
Copilot eller valfritt kommando) i första fliken och öppnar filer, med
ändringarna visade direkt i texten, i de andra flikarna.  Built-In Terminal
finns under.  Panelerna syns alltid och kan inte stängas.
Det nedre högra hörnet visar läget: Standard Mode i grönt, Input Mode i rött
och Select Mode i blått.


GENVÄGAR

Det aVim lägger till i Vim, i standardläge (allt utom Insert-läget).  Alla
andra Vim-tangenter är oförändrade.

    Tab / Shift+Tab         nästa panel / nästa flik i Main Panel
    Space d f t m           gå till Diff Explorer, File Explorer, Terminal,
                            Main Panel
    Space c, Ctrl+Shift+C   öppna Commit Dialog
    Ctrl+], Ctrl+Esc,       i en terminalpanel: lämna jobbet, så att
    Shift+Esc               tangenterna ovan fungerar igen
    Esc                     i Built-In Terminal: sluta skriva
    X                       stäng fliken för filen som visas
    Shift+Piltangenter      hoppa till nästa eller föregående ändring i en fil
    Enter / Space, l / h    i en explorer: öppna / stäng en katalog, öppna en
                            fil

Vissa terminaler skickar Ctrl+Shift+C som Ctrl+C och Ctrl/Shift+Esc som Esc; de
andra tangenterna fungerar alltid.  För egna tangenter se "g:avim_commit_key"
och "g:avim_leave_key" i ":help avim".


INSTÄLLNINGAR  (i din ~/.vimrc)

    g:avim_harness      kommando att köra i fliken Agent, hoppar över frågan
    g:avim_commit_key   extra tangenter som öppnar Commit Dialog
    g:avim_leave_key    extra tangenter som lämnar jobbet i en terminalpanel
    g:avim_icons        'plain' för markörer som fungerar i alla typsnitt


BYGGA

    cd src
    ./configure --with-features=huge --enable-terminal --disable-gui --without-x
    make
    VIMRUNTIME=../runtime ./avim

Se "src/INSTALL" för installation och ":help avim" för allt annat.


MEDVERKANDE

aVim underhålls av Luiz Parente.  Editorn under huven är Vim, skapad av Bram
Moolenaar och Vims bidragsgivare.  Vim är Charityware, se
"runtime/doc/uganda.txt".
