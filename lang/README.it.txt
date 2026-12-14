README.txt per aVim ("Agentic Vim"), versione 0.1.0, un fork di Vim 9.2.1514.


COS'È aVIM?

aVim è un fork di Vim per chi adotta un approccio alla programmazione che mette
l'IA al primo posto.

Se tu:

1. Programmi principalmente con l'IA,
2. Controlli quasi sempre solo i diff,
3. Hai bisogno di un modo migliore per gestire più sessioni di agenti e
   worktree,

Benvenuto a casa.  aVim è fatto per te.

Il nostro obiettivo è un'esperienza visiva moderna, senza le complicazioni di
installazioni, configurazioni e dipendenze di terze parti diverse.  Tutto è
integrato e funziona subito.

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

Il Diff Explorer elenca ciò che è cambiato.  Il Main Panel esegue il tuo agente
(Claude, Copilot o qualsiasi comando) nella prima scheda e apre i file, con le
modifiche mostrate nel testo, nelle altre schede.  Il Built-In Terminal è
sotto.  I pannelli sono sempre visibili e non si possono chiudere.
L'angolo in basso a destra mostra la modalità: Standard Mode in verde, Input
Mode in rosso e Select Mode in blu.


SCORCIATOIE

Ciò che aVim aggiunge a Vim, in Modalità Standard (tutto tranne la modalità
Inserimento).  Tutti gli altri tasti di Vim restano invariati.

    Tab / Shift+Tab         pannello successivo / scheda successiva del Main
                            Panel
    Space d f t m           vai al Diff Explorer, File Explorer, Terminal,
                            Main Panel
    Space c, Ctrl+Shift+C   apri il Commit Dialog
    Ctrl+], Ctrl+Esc,       in un pannello terminale: esci dal job, così i
    Shift+Esc               tasti sopra tornano a funzionare
    Esc                     nel Built-In Terminal: smetti di digitare
    X                       chiudi la scheda del file mostrato
    Shift+Frecce            vai alla modifica successiva o precedente in un
                            file
    Enter / Space, l / h    in un explorer: apri / chiudi una directory, apri
                            un file

Alcuni terminali inviano Ctrl+Shift+C come Ctrl+C e Ctrl/Shift+Esc come Esc; gli
altri tasti funzionano sempre.  Per usare tasti tuoi vedi "g:avim_commit_key" e
"g:avim_leave_key" in ":help avim".


IMPOSTAZIONI  (nel tuo ~/.vimrc)

    g:avim_harness      comando da eseguire nella scheda Agent, evita la
                        domanda
    g:avim_commit_key   tasti extra che aprono il Commit Dialog
    g:avim_leave_key    tasti extra che escono dal job in un pannello terminale
    g:avim_icons        'plain' per simboli che funzionano con ogni font


COMPILAZIONE

    cd src
    ./configure --with-features=huge --enable-terminal --disable-gui --without-x
    make
    VIMRUNTIME=../runtime ./avim

Vedi "src/INSTALL" per installare e ":help avim" per tutto il resto.


CREDITI

aVim è mantenuto da Luiz Parente.  L'editor sottostante è Vim, creato da Bram
Moolenaar e dai collaboratori di Vim.  Vim è Charityware, vedi
"runtime/doc/uganda.txt".
