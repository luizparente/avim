/* vi:set ts=4 sw=4 et:
 *
 * aVim session compositor.
 *
 * The parent owns the host terminal.  Each session is this process on its
 * own pty.  The compositor starts the editor on an inner pty and copies
 * bytes both ways.  Keys, resize, and the editor frame stay as they are.
 * The editor stays in this process group, so closing the session ends both.
 *
 * The Agent and the Built-In Terminal run in helper processes, see
 * avimagent.c.  Their cells are painted here, over the frame of the editor,
 * and only the cells that changed.  In Input Mode the keys go straight to the
 * helper.  The editor is not involved in either.
 *
 * Only processes, ptys, sockets and the main loop differ between systems.
 * Everything else is shared.
 */

#ifndef _WIN32
# define _GNU_SOURCE
#endif

#include "avimcomp.h"
#include "avimagent.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#ifdef _WIN32
# ifndef _WIN32_WINNT
#  define _WIN32_WINNT 0x0600
# endif
# define WIN32_LEAN_AND_MEAN
# include <winsock2.h>
# include <ws2tcpip.h>
# include <windows.h>
# ifdef _MSC_VER
#  pragma comment(lib, "ws2_32.lib")
# endif
# ifndef HPCON
#  define HPCON VOID*
# endif
# ifndef EXTENDED_STARTUPINFO_PRESENT
#  define EXTENDED_STARTUPINFO_PRESENT 0x00080000
# endif
# ifndef PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE
#  define PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE 0x00020016
# endif
# ifndef ENABLE_VIRTUAL_TERMINAL_PROCESSING
#  define ENABLE_VIRTUAL_TERMINAL_PROCESSING 0x0004
# endif
# ifndef CREATE_NO_WINDOW
#  define CREATE_NO_WINDOW 0x08000000
# endif
# ifndef ENABLE_VIRTUAL_TERMINAL_INPUT
#  define ENABLE_VIRTUAL_TERMINAL_INPUT 0x0200
# endif
#else
# include <arpa/inet.h>
# include <errno.h>
# include <fcntl.h>
# include <netinet/in.h>
# include <netinet/tcp.h>
# include <signal.h>
# include <stdlib.h>
# include <sys/ioctl.h>
# include <sys/select.h>
# include <sys/socket.h>
# include <sys/time.h>
# include <sys/wait.h>
# include <termios.h>
# include <time.h>
# include <unistd.h>
# ifdef __APPLE__
#  include <stdint.h>
#  include <mach-o/dyld.h>
# endif
extern char **environ;
#endif

#define COMP_PATH 4096
#define COMP_BUF  65536

static char exe_path[COMP_PATH];

    int
avimcomp_wanted(int argc, char **argv)
{
    int i;

    for (i = 1; i < argc; ++i)
        if (strcmp(argv[i], "--avim-compositor") == 0)
            return 1;
    return 0;
}

    static int
self_exe(const char *argv0)
{
#ifdef _WIN32
    DWORD n = GetModuleFileNameA(NULL, exe_path, sizeof exe_path);

    if (n > 0 && n < sizeof exe_path)
        return 1;
    if (argv0 != NULL)
    {
        snprintf(exe_path, sizeof exe_path, "%s", argv0);
        return 1;
    }
    return 0;
#else
# ifdef __linux__
    ssize_t n = readlink("/proc/self/exe", exe_path, sizeof exe_path - 1);

    if (n > 0)
    {
        static const char gone[] = " (deleted)";
        size_t gl = sizeof gone - 1;

        exe_path[n] = '\0';
        if ((size_t)n > gl && strcmp(exe_path + n - gl, gone) == 0)
            exe_path[n - gl] = '\0';
        return 1;
    }
# endif
# ifdef __APPLE__
    {
        uint32_t sz = sizeof exe_path;

        if (_NSGetExecutablePath(exe_path, &sz) == 0)
            return 1;
    }
# endif
    if (argv0 != NULL && strchr(argv0, '/') != NULL)
    {
        char *rp = realpath(argv0, exe_path);

        if (rp != NULL)
            return 1;
    }
    if (argv0 != NULL)
        snprintf(exe_path, sizeof exe_path, "%s", argv0);
    return argv0 != NULL;
#endif
}

/*
 * Processes, sockets and the clock {{{1
 */
typedef struct comp_panel_S comp_panel_T;

#ifndef _WIN32
typedef int comp_sock_T;
# define NO_SOCK (-1)
# define close_sock(s) close(s)
#else
typedef SOCKET comp_sock_T;
# define NO_SOCK INVALID_SOCKET
# define close_sock(s) closesocket(s)
#endif

static char comp_token[40];
static comp_sock_T listen_fd = NO_SOCK;

/*
 * The token keeps other users of this computer out: they can connect to the
 * port as well.
 */
    static void
make_token(void)
{
    unsigned char raw[16];
    int ok = 0;
    int i;

#ifndef _WIN32
    int fd = open("/dev/urandom", O_RDONLY);

    if (fd >= 0)
    {
        ok = read(fd, raw, sizeof raw) == (ssize_t)sizeof raw;
        close(fd);
    }
    if (!ok)
        snprintf(comp_token, sizeof comp_token, "%ld%ld",
                (long)getpid(), (long)time(NULL));
#else
    typedef BOOLEAN (APIENTRY *fn_gen_random)(PVOID, ULONG);
    HMODULE dll = LoadLibraryA("advapi32.dll");
    fn_gen_random gen = NULL;

    if (dll != NULL)
        gen = (fn_gen_random)(void *)GetProcAddress(dll, "SystemFunction036");
    if (gen != NULL)
        ok = gen(raw, sizeof raw);
    if (!ok)
        snprintf(comp_token, sizeof comp_token, "%lu%lu",
                (unsigned long)GetCurrentProcessId(),
                (unsigned long)GetTickCount());
#endif
    if (ok)
        for (i = 0; i < (int)sizeof raw; ++i)
            sprintf(comp_token + i * 2, "%02x", raw[i]);
}

#ifndef _WIN32

    static char **
editor_argv(int argc, char **argv)
{
    int     i, j, extra = 1;
    char    **a;

    for (i = 1; i < argc; ++i)
        if (strcmp(argv[i], "--avim-session") == 0)
            extra = 0;
    a = malloc((size_t)(argc + extra + 1) * sizeof(char *));
    if (a == NULL)
        return NULL;
    a[0] = argv[0];
    j = 1;
    for (i = 1; i < argc; ++i)
    {
        if (strcmp(argv[i], "--avim-compositor") == 0)
            continue;
        a[j++] = argv[i];
    }
    if (extra)
        a[j++] = "--avim-session";
    a[j] = NULL;
    return a;
}

static volatile sig_atomic_t got_winch;
static volatile sig_atomic_t got_term;
static volatile sig_atomic_t got_chld;
static pid_t editor_pid = -1;
static int inner_master = -1;
static int wake_rd = -1;
static int wake_wr = -1;

    static void
wake_loop(void)
{
    char b = 'w';
    int saved = errno;

    /* When the pipe is full the loop wakes up anyway. */
    if (wake_wr >= 0 && write(wake_wr, &b, 1) < 0)
        b = 0;
    errno = saved;
}

    static void
on_winch(int sig)
{
    (void)sig;
    got_winch = 1;
    wake_loop();
}

    static void
on_term(int sig)
{
    (void)sig;
    got_term = 1;
    wake_loop();
}

    /* Process-directed: a group-directed stop is discarded because this
     * session is orphaned.  Do not set got_term; the editor handles these. */
    static void
on_to_editor(int sig)
{
    int saved = errno;

    if (editor_pid > 1)
        kill(editor_pid, sig);
    errno = saved;
}

    static void
on_chld(int sig)
{
    (void)sig;
    got_chld = 1;
    wake_loop();
}

    static void
set_sig(int sig, void (*handler)(int))
{
    struct sigaction sa;

    memset(&sa, 0, sizeof sa);
    sa.sa_handler = handler;
    sigemptyset(&sa.sa_mask);
    /* No SA_RESTART: select() must return so editor exit is noticed. */
    sigaction(sig, &sa, NULL);
}

    static void
set_nonblock(int fd)
{
    int fl = fcntl(fd, F_GETFL);

    if (fl >= 0)
        fcntl(fd, F_SETFL, fl | O_NONBLOCK);
}

    static void
set_cloexec(int fd)
{
    int fl = fcntl(fd, F_GETFD);

    if (fl >= 0)
        fcntl(fd, F_SETFD, fl | FD_CLOEXEC);
}

    static long
now_ms(void)
{
    struct timeval tv;

    gettimeofday(&tv, NULL);
    return (long)tv.tv_sec * 1000 + (long)(tv.tv_usec / 1000);
}

    static void
comp_setenv(const char *name, const char *val)
{
    if (val == NULL)
        unsetenv(name);
    else
        setenv(name, val, 1);
}

    static void
sock_setup(int fd)
{
    int on = 1;

    set_nonblock(fd);
    set_cloexec(fd);
    (void)setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &on, sizeof on);
}

/* Read from a socket.  Returns 0 when there is nothing now, -1 when it is
 * closed. */
    static int
sock_read(int fd, char *buf, int size)
{
    for (;;)
    {
        ssize_t n = read(fd, buf, (size_t)size);

        if (n < 0 && errno == EINTR)
            continue;
        if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK))
            return 0;
        return n <= 0 ? -1 : (int)n;
    }
}

    static void
comp_write(int fd, const char *buf, size_t len)
{
    size_t off = 0;

    if (fd < 0)
        return;
    while (off < len)
    {
        ssize_t n = write(fd, buf + off, len - off);

        if (n < 0)
        {
            if (errno == EINTR)
                continue;
            if (errno == EAGAIN || errno == EWOULDBLOCK)
            {
                fd_set wf;
                struct timeval tv;

                FD_ZERO(&wf);
                FD_SET(fd, &wf);
                tv.tv_sec = 0;
                tv.tv_usec = 50000;
                (void)select(fd + 1, NULL, &wf, NULL, &tv);
                if (got_term)
                    return;
                continue;
            }
            return;
        }
        if (n == 0)
            return;
        off += (size_t)n;
    }
}

/* Returns the process, 0 when it could not be started. */
    static long
start_helper(void)
{
    pid_t pid = fork();

    if (pid == 0)
    {
        char *av[3];

        av[0] = exe_path;
        av[1] = "--avim-agent";
        av[2] = NULL;
        execve(exe_path, av, environ);
        _exit(127);
    }
    return pid > 0 ? (long)pid : 0;
}

#else /* _WIN32 */

typedef HRESULT (WINAPI *fn_create_pseudo_console)(COORD, HANDLE, HANDLE,
        DWORD, HPCON *);
typedef HRESULT (WINAPI *fn_resize_pseudo_console)(HPCON, COORD);
typedef void (WINAPI *fn_close_pseudo_console)(HPCON);

static fn_create_pseudo_console pCreatePseudoConsole;
static fn_resize_pseudo_console pResizePseudoConsole;
static fn_close_pseudo_console pClosePseudoConsole;

    static int
load_conpty(void)
{
    HMODULE dll = GetModuleHandleA("kernel32.dll");

    if (dll == NULL)
        return 0;
    pCreatePseudoConsole = (fn_create_pseudo_console)
        GetProcAddress(dll, "CreatePseudoConsole");
    pResizePseudoConsole = (fn_resize_pseudo_console)
        GetProcAddress(dll, "ResizePseudoConsole");
    pClosePseudoConsole = (fn_close_pseudo_console)
        GetProcAddress(dll, "ClosePseudoConsole");
    return pCreatePseudoConsole != NULL && pResizePseudoConsole != NULL
        && pClosePseudoConsole != NULL;
}

    static void
win_size(int *rows, int *cols)
{
    CONSOLE_SCREEN_BUFFER_INFO info;
    HANDLE out = GetStdHandle(STD_OUTPUT_HANDLE);

    if (GetConsoleScreenBufferInfo(out, &info))
    {
        int r = info.srWindow.Bottom - info.srWindow.Top + 1;
        int c = info.srWindow.Right - info.srWindow.Left + 1;

        if (r > 0)
            *rows = r;
        if (c > 0)
            *cols = c;
    }
}

    static char *
editor_cmdline(void)
{
    const char *src = GetCommandLineA();
    size_t n;
    char *dst, *p;

    if (src == NULL)
        return NULL;
    n = strlen(src) + 32;
    dst = malloc(n);
    if (dst == NULL)
        return NULL;
    memcpy(dst, src, strlen(src) + 1);
    p = strstr(dst, "--avim-compositor");
    if (p != NULL)
    {
        /* "--avim-compositor" is 17 bytes, "--avim-session" is 14. */
        memmove(p + 14, p + 17, strlen(p + 17) + 1);
        memcpy(p, "--avim-session", 14);
        return dst;
    }
    if (strstr(dst, "--avim-session") == NULL)
    {
        size_t len = strlen(dst);

        if (len + 16 < n)
            memcpy(dst + len, " --avim-session", 16);
    }
    return dst;
}

static HANDLE host_out = NULL;
static HANDLE host_in = NULL;
static HANDLE ed_in = NULL;
static HANDLE ed_out = NULL;
static HPCON ed_hpc = NULL;
static HANDLE editor_proc = NULL;
static HANDLE helper_proc[2] = { NULL, NULL };
static HANDLE sock_event = NULL;

    static long
now_ms(void)
{
    return (long)(GetTickCount() & 0x7fffffff);
}

    static void
comp_setenv(const char *name, const char *val)
{
    SetEnvironmentVariableA(name, val);
}

    static void
sock_setup(SOCKET fd)
{
    int on = 1;

    /* This also makes the socket non-blocking. */
    WSAEventSelect(fd, sock_event, FD_READ | FD_WRITE | FD_ACCEPT | FD_CLOSE);
    SetHandleInformation((HANDLE)fd, HANDLE_FLAG_INHERIT, 0);
    (void)setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, (char *)&on, sizeof on);
}

    static int
sock_read(SOCKET fd, char *buf, int size)
{
    int n = recv(fd, buf, size, 0);

    if (n == SOCKET_ERROR)
        return WSAGetLastError() == WSAEWOULDBLOCK ? 0 : -1;
    return n == 0 ? -1 : n;
}

    static void
comp_write(SOCKET fd, const char *buf, size_t len)
{
    size_t off = 0;

    if (fd == INVALID_SOCKET)
        return;
    while (off < len)
    {
        int n = send(fd, buf + off, (int)(len - off), 0);

        if (n == SOCKET_ERROR)
        {
            fd_set wf;
            struct timeval tv;

            if (WSAGetLastError() != WSAEWOULDBLOCK)
                return;
            FD_ZERO(&wf);
            FD_SET(fd, &wf);
            tv.tv_sec = 0;
            tv.tv_usec = 50000;
            (void)select(0, NULL, &wf, NULL, &tv);
            if (editor_proc != NULL
                    && WaitForSingleObject(editor_proc, 0) == WAIT_OBJECT_0)
                return;
            continue;
        }
        if (n == 0)
            return;
        off += (size_t)n;
    }
}

    static void
host_write(const char *buf, size_t len)
{
    size_t off = 0;

    while (host_out != NULL && off < len)
    {
        DWORD wrote = 0;

        if (!WriteFile(host_out, buf + off, (DWORD)(len - off), &wrote, NULL)
                || wrote == 0)
            return;
        off += wrote;
    }
}

static HANDLE started_proc = NULL;

    static long
start_helper(void)
{
    char cmdline[COMP_PATH + 32];
    STARTUPINFOA si;
    PROCESS_INFORMATION pi;

    snprintf(cmdline, sizeof cmdline, "\"%s\" --avim-agent", exe_path);
    memset(&si, 0, sizeof si);
    si.cb = sizeof si;
    memset(&pi, 0, sizeof pi);
    if (!CreateProcessA(exe_path, cmdline, NULL, NULL, FALSE,
                CREATE_NO_WINDOW, NULL, NULL, &si, &pi))
        return 0;
    CloseHandle(pi.hThread);
    started_proc = pi.hProcess;
    return 1;
}

#endif

    static int
start_listen(void)
{
    struct sockaddr_in addr;
#ifndef _WIN32
    socklen_t alen = sizeof addr;
#else
    int alen = sizeof addr;
    WSADATA wsa;
#endif
    comp_sock_T fd;
    char portbuf[16];

#ifdef _WIN32
    if (WSAStartup(MAKEWORD(2, 2), &wsa) != 0)
        return 0;
#endif
    fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd == NO_SOCK)
        return 0;
    memset(&addr, 0, sizeof addr);
    addr.sin_family = AF_INET;
    addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    addr.sin_port = 0;
    if (bind(fd, (struct sockaddr *)&addr, sizeof addr) != 0
            || listen(fd, 4) != 0
            || getsockname(fd, (struct sockaddr *)&addr, &alen) != 0)
    {
        close_sock(fd);
        return 0;
    }
    make_token();
    snprintf(portbuf, sizeof portbuf, "%d", ntohs(addr.sin_port));
    comp_setenv("AVIM_COMP_PORT", portbuf);
    comp_setenv("AVIM_COMP_TOKEN", comp_token);
    sock_setup(fd);
    listen_fd = fd;
    return 1;
}

/*
 * The panels {{{1
 */
/* Standard Mode with the cursor in the panel: the editor draws a copy. */
#define PANEL_STANDARD 0
/* The panel is painted here, the keys go to the editor. */
#define PANEL_OVERLAY  1
/* Input Mode: painted here, and the keys go to the helper. */
#define PANEL_INPUT    2

struct comp_panel_S
{
    const char  *who;		/* in the HELLO line */
    const char  *mode_ok;	/* the messages for the editor */
    const char  *leave;
    const char  *begin;
    const char  *text;
    const char  *colors;
    const char  *end;
    const char  *exited;

    comp_sock_T fd;
    long        pid;		/* zero: not started */
    long        gone;		/* when the process was found to be gone */
    long        ended;		/* when the last helper ended */
    char        *line;		/* what was received of a line */
    size_t      line_len;
    size_t      line_size;

    int         row, col, h, w;	/* where the window is, from one */
    int         show;
    int         mode;
    int         handover;	/* PANEL_STANDARD, not drawn by the editor yet */

    avim_cell_T *cells;		/* the screen of the helper */
    int         nrows, ncols;
    int         building;	/* in the middle of a frame */
    int         cur_row, cur_col, cur_vis;

    avim_cell_T *shown;		/* what the terminal shows in the window */
    int         shown_row, shown_col, shown_h, shown_w;
    int         on;		/* "shown" is valid */

    char        **sent;		/* the rows that the editor has */
    int         nsent;
    int         copy_due;
    int         copy_wait;	/* the editor did not take the last one yet */
    long        copy_ms;
};

static comp_panel_T panels[2] = {
    { "agent", "MODEOK", "LEAVE\n", "BEGINSHADOW", "SHADOW", "SHADOWHL",
        "ENDSHADOW\n", "AGENTEXIT", NO_SOCK, 0, 0, 0, NULL, 0, 0, 1, 1, 0, 0, 0,
        0, 0, NULL, 0, 0, 0, 0, 0, 1, NULL, 0, 0, 0, 0, 0, NULL, 0, 0, 0, 0 },
    { "shell", "SHELLMODEOK", "LEAVESHELL\n", "BEGINSHELL", "SHELLTEXT",
        "SHELLHL", "ENDSHELL\n", "SHELLEXIT", NO_SOCK, 0, 0, 0, NULL, 0, 0, 1, 1,
        0, 0, 0, 0, 0, NULL, 0, 0, 0, 0, 0, 1, NULL, 0, 0, 0, 0, 0, NULL, 0,
        0, 0, 0 }
};
#define agent_panel (&panels[0])
#define shell_panel (&panels[1])
#define FOR_PANELS(p) for ((p) = panels; (p) < panels + 2; ++(p))

static comp_sock_T editor_fd = NO_SOCK;
static comp_panel_T *focus_panel = agent_panel;	/* NULL for other windows */
static int cursor_hidden = 0;
static int overlay_dirty = 0;
/* Messages of the editor scrolled over the windows. */
static int messages_shown = 0;
#define COMP_POPUPS 32
static int popup_n = 0;
static int popup_rect[COMP_POPUPS][4];
static int screen_rows = 24;
static int screen_cols = 80;

    static void
send_editor(const char *msg)
{
    comp_write(editor_fd, msg, strlen(msg));
}

    static int
cell_covered(int row, int col)
{
    int i;

    for (i = 0; i < popup_n; ++i)
    {
        int top = popup_rect[i][0];
        int left = popup_rect[i][1];
        int height = popup_rect[i][2];
        int width = popup_rect[i][3];

        if (row >= top && row < top + height
                && col >= left && col < left + width)
            return 1;
    }
    return 0;
}

    static int
in_hole(const comp_panel_T *p, int row, int col)
{
    return p->show && row >= p->row && row < p->row + p->h
        && col >= p->col && col < p->col + p->w;
}

/* A cell in "shown" that has to be painted, whatever it should show. */
#define LEN_UNKNOWN 255

/* Forget what the terminal shows in part of a row, in screen columns. */
    static void
touch_cells(int row, int from, int to)
{
    comp_panel_T *p;

    FOR_PANELS(p)
    {
        int c = from - p->shown_col - 1;
        int end = to - p->shown_col + 1;
        int r = row - p->shown_row;

        if (!p->on || r < 0 || r >= p->shown_h)
            continue;
        /* One more on both sides: half a wide character may be gone. */
        if (c < 0)
            c = 0;
        if (end >= p->shown_w)
            end = p->shown_w - 1;
        if (from > p->shown_col + p->shown_w - 1 || to < p->shown_col)
            continue;
        for (; c <= end; ++c)
            p->shown[r * p->shown_w + c].len = LEN_UNKNOWN;
        overlay_dirty = 1;
    }
}

    static void
touch_all(void)
{
    int row;

    for (row = 1; row <= screen_rows; ++row)
        touch_cells(row, 1, screen_cols);
}

/*
 * The output of the editor {{{1
 *
 * It goes to the terminal as it is.  Here it is followed, to know when
 * another escape sequence can be put in between, and which cells of the
 * panels it may have changed.  Where that is not certain all are painted
 * again.
 */
#define ED_GROUND   0
#define ED_ESC	    1
#define ED_CSI	    2
#define ED_STRING   3	/* OSC, DCS and the like */
#define ED_STRING_ESC 4
#define ED_CHARSET  5

static int ed_state = ED_GROUND;
static int ed_utf8 = 0;		/* bytes missing in a character */
static char ed_csi[64];
static int ed_csi_len = 0;
static long ed_ms = 0;		/* when the last output came */
static int ed_row = 0;		/* zero: not known */
static int ed_col = 1;		/* the cursor is between these */
static int ed_col_max = 1;
static int ed_bottom = 0;	/* of the scroll region, zero: the screen */
static int ed_vis = 1;		/* the editor shows the cursor */
static int ed_show = 0;		/* the last sequence was to show it */
static int ed_blink_due = 0;	/* blinking was switched off with it */
static int ed_sync = 0;		/* in a synchronized update */
static int ed_left = 0;		/* it left the alternate screen */

    static void
ed_text(int wide)
{
    if (ed_row < 1 || ed_col_max > screen_cols)
    {
        touch_all();
        ed_row = 0;
        return;
    }
    touch_cells(ed_row, ed_col, ed_col_max + wide);
    if (!wide)
        ++ed_col;
    ed_col_max += 1 + wide;
}

    static void
ed_line_feed(void)
{
    if (ed_row < 1 || ed_row >= (ed_bottom > 0 ? ed_bottom : screen_rows))
        touch_all();
    else
        ++ed_row;
}

    static void
ed_csi_done(int final)
{
    int arg[2] = { 0, 0 };
    int n = 0;
    char *s = ed_csi;
    int one;

    ed_csi[ed_csi_len] = '\0';
    ed_show = 0;
    if (*s == '?' && (final == 'h' || final == 'l'))
    {
        int on = final == 'h';
        int blink = 0;

        for (++s; *s != '\0'; ++s)
        {
            int mode = (int)strtol(s, &s, 10);

            if (mode == 25)
                ed_vis = ed_show = on;
            else if (mode == 12)
                blink = on;
            else if (mode == 2026)
                ed_sync = on;
            else if (mode == 47 || mode == 1047 || mode == 1049)
            {
                ed_left = !on;
                ed_row = 0;
                touch_all();
                overlay_dirty = 1;
            }
            if (*s != ';')
                break;
        }
        if (ed_show && blink)
            ed_show = 2;
        return;
    }
    if (*s != '\0' && (*s < '0' || *s > ';'))
        return;		/* a private sequence, does not draw */
    if (final == 'm' || final == 'h' || final == 'l' || final == 'n'
            || final == 'c' || final == 'q' || final == 't' || final == 's')
        return;
    while (n < 2 && *s != '\0')
    {
        arg[n++] = (int)strtol(s, &s, 10);
        if (*s != ';')
            break;
        ++s;
    }
    one = arg[0] > 0 ? arg[0] : 1;
    switch (final)
    {
        case 'H':
        case 'f':
            ed_row = one;
            ed_col = ed_col_max = arg[1] > 0 ? arg[1] : 1;
            return;
        case 'A':
            ed_row = ed_row > one ? ed_row - one : ed_row > 0;
            return;
        case 'B':
            if (ed_row > 0)
                ed_row = ed_row + one > screen_rows ? screen_rows
                    : ed_row + one;
            return;
        case 'C':
            ed_col += one;
            ed_col_max += one;
            return;
        case 'D':
            ed_col = ed_col > one ? ed_col - one : 1;
            ed_col_max = ed_col_max > one ? ed_col_max - one : 1;
            return;
        case 'G':
            ed_col = ed_col_max = one;
            return;
        case 'd':
            ed_row = one;
            return;
        case 'K':
            if (ed_row > 0)
            {
                touch_cells(ed_row, arg[0] == 0 ? ed_col : 1,
                        arg[0] == 1 ? ed_col_max : screen_cols);
                return;
            }
            break;
        case 'X':
        case 'b':
            if (ed_row > 0)
            {
                touch_cells(ed_row, ed_col, ed_col_max + one);
                if (final == 'b')
                {
                    ed_col += one;
                    ed_col_max += 2 * one;
                }
                return;
            }
            break;
        case '@':
        case 'P':
            if (ed_row > 0)
            {
                touch_cells(ed_row, ed_col, screen_cols);
                return;
            }
            break;
        case 'r':
            ed_bottom = arg[1];
            ed_row = ed_col = ed_col_max = 1;
            return;
    }
    touch_all();
    if (final != 'J' && final != 'L' && final != 'M' && final != 'S'
            && final != 'T')
        ed_row = 0;
}

/* Who the cursor is for. */
#define CURSOR_EDITOR 0
#define CURSOR_PANEL  1
#define CURSOR_NOBODY 2

static int cursor_owner(int *row, int *col);

/* May change "s": the editor does not show a cursor that is not its own. */
    static void
ed_track(char *s, int n)
{
    int i;

    ed_ms = now_ms();
    for (i = 0; i < n; ++i)
    {
        unsigned char c = (unsigned char)s[i];

        switch (ed_state)
        {
        case ED_GROUND:
            if (ed_utf8 > 0 && (c & 0xc0) == 0x80)
            {
                --ed_utf8;
                break;
            }
            ed_utf8 = 0;
            if (c == 0x1b)
                ed_state = ED_ESC;
            else if (c >= 0xc0)
            {
                ed_utf8 = c >= 0xf0 ? 3 : c >= 0xe0 ? 2 : 1;
                ed_text(1);
            }
            else if (c >= 0x20)
                ed_text(0);
            else if (c == '\r')
                ed_col = ed_col_max = 1;
            else if (c == '\n')
                ed_line_feed();
            else if (c == '\b')
            {
                ed_col -= ed_col > 1;
                ed_col_max -= ed_col_max > 1;
            }
            else if (c == '\t')
                ed_col_max = screen_cols;
            break;
        case ED_ESC:
            ed_state = ED_GROUND;
            if (c == '[')
            {
                ed_state = ED_CSI;
                ed_csi_len = 0;
            }
            else if (c == ']' || c == 'P' || c == 'X' || c == '^' || c == '_')
                ed_state = ED_STRING;
            else if (c == '(' || c == ')' || c == '*' || c == '+' || c == '#'
                    || c == '%' || c == ' ')
                ed_state = ED_CHARSET;
            else if (c == '8')
                ed_row = 0;
            else if (c == 'M' || c == 'D' || c == 'E' || c == 'c')
            {
                touch_all();
                ed_row = 0;
            }
            break;
        case ED_CSI:
            if (c >= 0x40 && c <= 0x7e)
            {
                ed_state = ED_GROUND;
                ed_csi_done(c);
                /* The terminal would show it where the editor has it, in the
                 * middle of a panel, until overlay_paint() is next.  That
                 * one shows the cursor when it has to be. */
                if (ed_show && !ed_left
                        && cursor_owner(NULL, NULL) != CURSOR_EDITOR)
                {
                    s[i] = 'l';
                    if (ed_show == 2)
                        ed_blink_due = 1;
                }
            }
            else if (ed_csi_len + 1 < (int)sizeof ed_csi)
                ed_csi[ed_csi_len++] = (char)c;
            break;
        case ED_STRING:
            if (c == 0x07)
                ed_state = ED_GROUND;
            else if (c == 0x1b)
                ed_state = ED_STRING_ESC;
            break;
        case ED_STRING_ESC:
            ed_state = c == '\\' ? ED_GROUND : ED_STRING;
            break;
        default:
            ed_state = ED_GROUND;
            break;
        }
    }
}

/* The editor stopped in the middle of something.  The rest normally is there
 * at once, do not wait for it forever. */
#define ED_PARTIAL_MAX 100

    static int
ed_partial(void)
{
    return ed_state != ED_GROUND || ed_utf8 > 0;
}

/*
 * Painting {{{1
 */
static char *paint_buf = NULL;
static size_t paint_len = 0;
#ifndef _WIN32
static size_t paint_off = 0;	/* what was written already */
#endif
static size_t paint_size = 0;

/* The colors that the terminal has now. */
static int pen_known = 0;
static unsigned int pen_fg, pen_bg;
static int pen_attr;

/* The cursor.  While it is in a panel, the place where the editor left it is
 * saved in the terminal, and has to be restored before the editor goes on. */
static int cursor_moved = 0;
static int cursor_row = 0;
static int cursor_col = 0;
static int cursor_vis = -1;	/* -1: not known */

    static void
paint_add(const char *s, size_t n)
{
    if (paint_len + n > paint_size)
    {
        size_t size = paint_size > 0 ? paint_size : 65536;
        char *grown;

        while (size < paint_len + n)
            size *= 2;
        grown = realloc(paint_buf, size);
        if (grown == NULL)
            return;
        paint_buf = grown;
        paint_size = size;
    }
    memcpy(paint_buf + paint_len, s, n);
    paint_len += n;
}

    static void
paint_str(const char *s)
{
    paint_add(s, strlen(s));
}

    static void
paint_move(int row, int col)
{
    char seq[32];

    paint_add(seq, (size_t)snprintf(seq, sizeof seq, "\033[%d;%dH", row, col));
}

/* Some terminals show 24-bit colors as something else. */
    static int
has_truecolor(void)
{
    static int known = -1;

    if (known < 0)
    {
        const char *color = getenv("COLORTERM");
        const char *prog = getenv("TERM_PROGRAM");
        const char *term = getenv("TERM");

        known = (color != NULL && (strcmp(color, "truecolor") == 0
                        || strcmp(color, "24bit") == 0))
            || !((prog != NULL && strcmp(prog, "Apple_Terminal") == 0)
                    || (getenv("STY") != NULL && term != NULL
                        && strncmp(term, "screen", 6) == 0));
    }
    return known;
}

/* The nearest of the 256 colors, not one that a theme changes. */
    static int
color_256(unsigned int rgb)
{
    static const int cube[] = { 0, 95, 135, 175, 215, 255 };
    int v[3], at[3];
    int i, grey, level, far_cube = 0, far_grey = 0;

    for (i = 0; i < 3; ++i)
    {
        v[i] = (int)(rgb >> (16 - 8 * i) & 0xff);
        at[i] = v[i] < 48 ? 0 : v[i] < 115 ? 1 : (v[i] - 35) / 40;
    }
    grey = ((v[0] + v[1] + v[2]) / 3 - 3) / 10;
    grey = grey < 0 ? 0 : grey > 23 ? 23 : grey;
    level = 8 + 10 * grey;
    for (i = 0; i < 3; ++i)
    {
        far_cube += (v[i] - cube[at[i]]) * (v[i] - cube[at[i]]);
        far_grey += (v[i] - level) * (v[i] - level);
    }
    return far_grey < far_cube ? 232 + grey
        : 16 + 36 * at[0] + 6 * at[1] + at[2];
}

    static void
paint_pen(const avim_cell_T *cell)
{
    char seq[96];
    int n;

    if (pen_known && pen_fg == cell->fg && pen_bg == cell->bg
            && pen_attr == cell->attr)
        return;
    pen_known = 1;
    pen_fg = cell->fg;
    pen_bg = cell->bg;
    pen_attr = cell->attr;
    n = snprintf(seq, sizeof seq, "\033[0%s%s%s%s",
            (pen_attr & AVIM_ATTR_BOLD) ? ";1" : "",
            (pen_attr & AVIM_ATTR_ITALIC) ? ";3" : "",
            (pen_attr & AVIM_ATTR_UNDERLINE) ? ";4" : "",
            (pen_attr & AVIM_ATTR_STRIKE) ? ";9" : "");
    if (has_truecolor())
        n += snprintf(seq + n, sizeof seq - (size_t)n,
                ";38;2;%u;%u;%u;48;2;%u;%u;%um",
                pen_fg >> 16 & 0xff, pen_fg >> 8 & 0xff, pen_fg & 0xff,
                pen_bg >> 16 & 0xff, pen_bg >> 8 & 0xff, pen_bg & 0xff);
    else
        n += snprintf(seq + n, sizeof seq - (size_t)n, ";38;5;%d;48;5;%dm",
                color_256(pen_fg), color_256(pen_bg));
    paint_add(seq, (size_t)n);
}

    static int
cell_is_space(const avim_cell_T *cell)
{
    return cell->len == 1 && cell->text[0] == ' '
        && (cell->attr & (AVIM_ATTR_UNDERLINE | AVIM_ATTR_STRIKE)) == 0;
}

#define DIM_COLOR 0x6c6c6c

/*
 * The text color of "cell" in a panel that does not have the cursor.
 */
    static unsigned int
dim_color(const avim_cell_T *cell)
{
    const unsigned char *s = (const unsigned char *)cell->text;
    unsigned int fg = cell->fg;

    /* Hidden text stays hidden. */
    if (fg == cell->bg)
        return fg;
    /* U+2580 to U+259F: a block is not text but part of a surface, such as
     * the edge of an input field, next to cells with that background.  Grey
     * must not make it stand out. */
    if (cell->len == 3 && s[0] == 0xe2 && s[1] == 0x96 && s[2] < 0xa0
            && ((fg >> 16 & 0xff) * 299 + (fg >> 8 & 0xff) * 587
                + (fg & 0xff) * 114) / 1000 <= (DIM_COLOR & 0xff))
        return fg;
    return DIM_COLOR;
}

/*
 * Get what the window of "p" has to show at "r" and "c", which are from zero.
 */
    static void
want_cell(const comp_panel_T *p, int r, int c, avim_cell_T *cell)
{
    int half = 0;

    if (r < p->nrows && c < p->ncols)
        *cell = p->cells[r * p->ncols + c];
    else
        avim_cell_blank(cell);
    /* Half a wide character cannot be painted. */
    if (cell->width == 2)
        half = c + 1 >= p->w || p->col + c >= screen_cols
            || cell_covered(p->row + r, p->col + c + 1);
    else if (cell->width == 0)
        half = c == 0 || cell_covered(p->row + r, p->col + c - 1);
    if (half)
    {
        unsigned int bg = cell->bg;

        avim_cell_blank(cell);
        cell->bg = bg;
    }
    if (cell_is_space(cell))
    {
        /* These do not show. */
        cell->fg = AVIM_CELL_FG;
        cell->attr = 0;
    }
    else if (p != focus_panel)
        cell->fg = dim_color(cell);
}

/*
 * Whether terminals agree about the width of the character in "cell".  After
 * another one the cursor has to be placed.
 */
    static int
width_is_certain(const avim_cell_T *cell)
{
    const unsigned char *s = (const unsigned char *)cell->text;
    unsigned int c;

    if (cell->len == 1)
        return 1;
    if (cell->len == 2 && s[0] < 0xcc)
        return 1;		/* before U+0300 */
    if (cell->len != 3)
        return 0;
    c = (unsigned int)(s[0] & 0x0f) << 12 | (unsigned int)(s[1] & 0x3f) << 6
        | (s[2] & 0x3f);
    if (cell->width == 2)
        return (c >= 0x3041 && c < 0xa000) || (c >= 0xac00 && c < 0xd7a4);
    return (c >= 0x2010 && c < 0x2028) || (c >= 0x2500 && c < 0x25a0)
        || (c >= 0x2800 && c < 0x2900);
}

static int paint_begun = 0;

static void read_editor(void);

    static void
paint_begin(void)
{
    if (paint_begun)
        return;
    paint_begun = 1;
    pen_known = 0;
    /* Hide before the first cursor move.  A terminal that ignores
     * synchronized updates would otherwise flash the cursor. */
    paint_str("\033[?25l");
    if (!ed_sync)
        paint_str("\033[?2026h");
    if (!cursor_moved)
        paint_str("\0337");
}

    static void
paint_panel(comp_panel_T *p)
{
    int r, c;

    for (r = 0; r < p->h && p->row + r <= screen_rows; ++r)
    {
        int at = -1;		/* where the cursor is */
        int force = -1;

        for (c = 0; c < p->w && p->col + c <= screen_cols; ++c)
        {
            avim_cell_T *shown = p->shown + r * p->w + c;
            avim_cell_T cell, second;

            if (cell_covered(p->row + r, p->col + c))
            {
                shown->len = LEN_UNKNOWN;
                continue;
            }
            want_cell(p, r, c, &cell);
            if (cell.width == 2)
                want_cell(p, r, c + 1, &second);
            if (force != c && memcmp(shown, &cell, sizeof cell) == 0
                    && (cell.width != 2
                        || memcmp(shown + 1, &second, sizeof second) == 0))
            {
                if (cell.width == 2)
                    ++c;
                continue;
            }
            paint_begin();
            if (at != c)
                paint_move(p->row + r, p->col + c);
            paint_pen(&cell);
            if (cell.width == 2 && !width_is_certain(&cell))
            {
                /* The terminal may use one cell for it. */
                paint_str("  ");
                paint_move(p->row + r, p->col + c);
            }
            paint_add(cell.text, cell.len);
            at = width_is_certain(&cell) ? c + cell.width : -1;
            *shown = cell;
            if (cell.width == 2)
            {
                shown[1] = second;
                ++c;
            }
            else if (at < 0)
                force = c + 1;	/* or two */
        }
    }
}

/* Whether "p" is painted here now. */
    static int
panel_painted(const comp_panel_T *p)
{
    return p->show && p->h > 0 && p->w > 0
        && (p->mode != PANEL_STANDARD || p->handover)
        && !messages_shown && !ed_left;
}

/*
 * Get who the cursor is for now.  For CURSOR_PANEL its place on the screen is
 * put in "row" and "col", unless they are NULL.
 */
    static int
cursor_owner(int *row, int *col)
{
    const comp_panel_T *p = focus_panel;
    int r, c;

    if (cursor_hidden)
        return CURSOR_NOBODY;
    if (p == NULL || p->mode != PANEL_INPUT || !panel_painted(p))
        return CURSOR_EDITOR;
    r = p->row + (p->cur_row < p->h ? p->cur_row : p->h - 1);
    c = p->col + (p->cur_col < p->w ? p->cur_col : p->w - 1);
    if (cell_covered(r, c))
        return CURSOR_NOBODY;
    if (row != NULL)
        *row = r;
    if (col != NULL)
        *col = c;
    return CURSOR_PANEL;
}

    static void
overlay_paint(void)
{
    comp_panel_T *p;
    int row = 0, col = 0, vis;
    int owner, in_panel;

    overlay_dirty = 0;
    paint_begun = 0;
    FOR_PANELS(p)
    {
        if (!panel_painted(p))
        {
            p->on = 0;
            continue;
        }
        if (p->building)
            continue;		/* there is more when the frame is complete */
        if (!p->on || p->shown_row != p->row || p->shown_col != p->col
                || p->shown_h != p->h || p->shown_w != p->w)
        {
            size_t n = (size_t)p->h * (size_t)p->w;
            avim_cell_T *grown = realloc(p->shown, n * sizeof *grown);
            size_t i;

            if (grown == NULL)
                continue;
            for (i = 0; i < n; ++i)
                grown[i].len = LEN_UNKNOWN;
            p->shown = grown;
            p->shown_row = p->row;
            p->shown_col = p->col;
            p->shown_h = p->h;
            p->shown_w = p->w;
            p->on = 1;
        }
        paint_panel(p);
    }

    owner = cursor_owner(&row, &col);
    in_panel = owner == CURSOR_PANEL;
    vis = in_panel ? focus_panel->cur_vis : owner == CURSOR_EDITOR && ed_vis;
    if (ed_blink_due)
    {
        ed_blink_due = 0;
        paint_str("\033[?12h");
    }
    if (!paint_begun && in_panel == cursor_moved && vis == cursor_vis
            && (!in_panel || (row == cursor_row && col == cursor_col)))
        return;
    /* Before it is moved, or it shows in the new place. */
    if (!vis && !paint_begun)
        paint_str("\033[?25l");
    if (in_panel)
    {
        if (!paint_begun && !cursor_moved)
            paint_str("\0337");
        if (paint_begun)
            paint_str("\033[0m");
        paint_move(row, col);
    }
    else if (paint_begun || cursor_moved)
        paint_str("\033[0m\0338");
    if (vis)
        paint_str("\033[?25h");
    if (paint_begun && !ed_sync)
        paint_str("\033[?2026l");
    cursor_moved = in_panel;
    cursor_row = row;
    cursor_col = col;
    cursor_vis = vis;
}

/* Call this with every piece of editor output, before it is written.  "s" may
 * be changed, see ed_track(). */
    static void
editor_output(char *s, int n)
{
    /* Who the cursor is for depends on what the editor said before it. */
    read_editor();
    if (cursor_moved)
    {
        paint_str("\033[?25l\0338");
        cursor_moved = 0;
    }
    ed_track(s, n);
    /* The editor may have shown the cursor again. */
    cursor_vis = -1;
    overlay_dirty = 1;
}

/*
 * The copy for the editor {{{1
 *
 * In Standard Mode the editor draws the panel, so that the cursor line, a
 * selection and a search work there.  Only rows that changed are sent, and
 * the next ones after the editor took the last.
 */
static char *copy_buf = NULL;
static size_t copy_size = 0;

    static void
copy_free(comp_panel_T *p)
{
    int r;

    for (r = 0; r < p->nsent; ++r)
        free(p->sent[r]);
    free(p->sent);
    p->sent = NULL;
    p->nsent = 0;
}

/*
 * Put row "r" of "p" in "copy_buf": a SHADOW line with the text and a
 * SHADOWHL line with the colors, "col,len,fg,bg,attr;" for each run of cells.
 * "col" is a byte column from one and "len" a byte count, as text properties
 * take them.  "bg" is empty for the background of the panel, so that the
 * cursor line and a selection still show there.
 */
    static size_t
copy_row(const comp_panel_T *p, int r)
{
    const avim_cell_T *row = p->cells + r * p->ncols;
    int ncols = p->ncols;
    size_t need = (size_t)ncols * (AVIM_CELL_TEXT + 64) + 128;
    size_t n, col = 1, start = 0, len = 0;
    unsigned int fg = 0, bg = 0;
    int attr = 0;
    int c;

    if (need > copy_size)
    {
        char *grown = realloc(copy_buf, need);

        if (grown == NULL)
            return 0;
        copy_buf = grown;
        copy_size = need;
    }
    while (ncols > 0 && cell_is_space(row + ncols - 1)
            && row[ncols - 1].bg == AVIM_CELL_BG)
        --ncols;
    n = (size_t)sprintf(copy_buf, "%s %d ", p->text, r);
    for (c = 0; c < ncols; ++c)
    {
        memcpy(copy_buf + n, row[c].text, row[c].len);
        n += row[c].len;
    }
    n += (size_t)sprintf(copy_buf + n, "\n%s %d ", p->colors, r);
    for (c = 0; c <= ncols; ++c)
    {
        const avim_cell_T *cell = row + c;
        int more = c < ncols;

        /* The color of the text does not show on a blank cell. */
        if (more && start != 0 && cell->bg == bg
                && ((cell->fg == fg && cell->attr == attr)
                    || (cell_is_space(cell)
                        && (attr & (AVIM_ATTR_UNDERLINE | AVIM_ATTR_STRIKE))
                                                                      == 0)))
        {
            len += cell->len;
            col += cell->len;
            continue;
        }
        if (start != 0)
        {
            n += (size_t)sprintf(copy_buf + n, "%u,%u,%06x,", (unsigned)start,
                    (unsigned)len, fg);
            if (bg != AVIM_CELL_BG)
                n += (size_t)sprintf(copy_buf + n, "%06x", bg);
            n += (size_t)sprintf(copy_buf + n, ",%d;", attr);
            start = 0;
        }
        if (!more)
            break;
        if (!cell_is_space(cell) || cell->bg != AVIM_CELL_BG)
        {
            start = col;
            len = cell->len;
            fg = cell->fg;
            bg = cell->bg;
            attr = cell->attr;
        }
        col += cell->len;
    }
    copy_buf[n++] = '\n';
    copy_buf[n] = '\0';
    return n;
}

    static void
copy_send(comp_panel_T *p, int all)
{
    char msg[48];
    int r;

    p->copy_due = 0;
    p->copy_ms = now_ms();
    if (editor_fd == NO_SOCK)
        return;
    if (all || p->nsent != p->nrows)
    {
        copy_free(p);
        p->sent = calloc((size_t)p->nrows + 1, sizeof(char *));
        if (p->sent == NULL)
            return;
        p->nsent = p->nrows;
    }
    p->copy_wait = 1;
    snprintf(msg, sizeof msg, "%s %d\n", p->begin, p->nrows);
    send_editor(msg);
    for (r = 0; r < p->nrows; ++r)
    {
        size_t n = copy_row(p, r);

        if (n == 0 || (p->sent[r] != NULL && strcmp(p->sent[r], copy_buf) == 0))
            continue;
        comp_write(editor_fd, copy_buf, n);
        free(p->sent[r]);
        p->sent[r] = malloc(n + 1);
        if (p->sent[r] != NULL)
            memcpy(p->sent[r], copy_buf, n + 1);
    }
    send_editor(p->end);
}

#define COPY_INTERVAL 30

    static int
copy_wanted(const comp_panel_T *p)
{
    return p->copy_due && !p->copy_wait && !p->building
        && p->mode == PANEL_STANDARD;
}

/* The time since "then", which may have been before the clock was set back. */
    static long
since(long then)
{
    long ms = now_ms() - then;

    return ms < 0 ? 100000 : ms;
}

    static void
flush_copies(void)
{
    comp_panel_T *p;

    FOR_PANELS(p)
        if (copy_wanted(p) && since(p->copy_ms) >= COPY_INTERVAL)
            copy_send(p, 0);
}

/*
 * Keys and the mouse {{{1
 */
    static int
mouse_seq(const unsigned char *p, int n, int *btn, int *col, int *row,
        int *press, int *kind)
{
    int i;
    int b = 0, c = 0, r = 0;

    if (n < 1 || p[0] != 0x1b)
        return 0;
    if (n < 2)
        return -1;
    if (p[1] != '[')
        return 0;
    if (n < 3)
        return -1;
    /* SGR: ESC [ < btn ; col ; row M/m */
    if (p[2] == '<')
    {
        i = 3;
        if (i >= n)
            return -1;
        if (p[i] < '0' || p[i] > '9')
            return 0;
        while (i < n && p[i] >= '0' && p[i] <= '9')
            b = b * 10 + (p[i++] - '0');
        if (i >= n)
            return -1;
        if (p[i++] != ';')
            return 0;
        if (i >= n)
            return -1;
        if (p[i] < '0' || p[i] > '9')
            return 0;
        while (i < n && p[i] >= '0' && p[i] <= '9')
            c = c * 10 + (p[i++] - '0');
        if (i >= n)
            return -1;
        if (p[i++] != ';')
            return 0;
        if (i >= n)
            return -1;
        if (p[i] < '0' || p[i] > '9')
            return 0;
        while (i < n && p[i] >= '0' && p[i] <= '9')
            r = r * 10 + (p[i++] - '0');
        if (i >= n)
            return -1;
        if (p[i] != 'M' && p[i] != 'm')
            return 0;
        *btn = b;
        *col = c;
        *row = r;
        *press = p[i] == 'M';
        *kind = 1;
        return i + 1;
    }
    /* X10: ESC [ M Cb Cx Cy */
    if (p[2] == 'M')
    {
        if (n < 6)
            return -1;
        *btn = p[3];
        *col = (int)p[4] - 32;
        *row = (int)p[5] - 32;
        *press = (p[3] & 3) != 3;
        *kind = 2;
        return 6;
    }
    /* urxvt: ESC [ btn ; col ; row M */
    if (p[2] >= '0' && p[2] <= '9')
    {
        i = 2;
        while (i < n && p[i] >= '0' && p[i] <= '9')
            b = b * 10 + (p[i++] - '0');
        if (i >= n)
            return -1;
        if (p[i] != ';')
            return 0;
        ++i;
        if (i >= n)
            return -1;
        if (p[i] < '0' || p[i] > '9')
            return 0;
        while (i < n && p[i] >= '0' && p[i] <= '9')
            c = c * 10 + (p[i++] - '0');
        if (i >= n)
            return -1;
        if (p[i++] != ';')
            return 0;
        if (i >= n)
            return -1;
        if (p[i] < '0' || p[i] > '9')
            return 0;
        while (i < n && p[i] >= '0' && p[i] <= '9')
            r = r * 10 + (p[i++] - '0');
        if (i >= n)
            return -1;
        if (p[i] != 'M')
            return 0;
        *btn = b;
        *col = c;
        *row = r;
        *press = 1;
        *kind = 3;
        return i + 1;
    }
    return 0;
}

/* What was typed and not given to anyone yet. */
static unsigned char key_buf[2 * COMP_BUF];
static int key_len = 0;
static long key_ms = 0;		/* when the last of it came */
static int key_paste = 0;	/* in a bracketed paste */
static unsigned char key_slash[16];	/* CTRL-\ that waits for CTRL-N */
static int key_slash_len = 0;
/* Input Mode began.  What was typed before that comes from the editor, and
 * has to go first. */
static int key_hold = 0;
static long key_hold_ms = 0;
#define KEY_HOLD_MAX 500

/* Keys for the editor. */
static char ed_keys[3 * COMP_BUF];
static int ed_keys_off = 0;
static int ed_keys_len = 0;

static comp_panel_T *mouse_grab = NULL;	/* a button was pressed there */
static int mouse_button = 0;

    static void
queue_editor(const unsigned char *s, int n)
{
    if (ed_keys_off > 0)
    {
        memmove(ed_keys, ed_keys + ed_keys_off,
                (size_t)(ed_keys_len - ed_keys_off));
        ed_keys_len -= ed_keys_off;
        ed_keys_off = 0;
    }
    if (n > (int)sizeof ed_keys - ed_keys_len)
        n = (int)sizeof ed_keys - ed_keys_len;
    memcpy(ed_keys + ed_keys_len, s, (size_t)n);
    ed_keys_len += n;
}

    static void
send_helper_keys(comp_panel_T *p, const unsigned char *s, int n)
{
    char hdr[32];

    if (p->fd == NO_SOCK || n <= 0)
        return;
    while (n > 0)
    {
        int part = n < COMP_BUF ? n : COMP_BUF;

        comp_write(p->fd, hdr,
                (size_t)snprintf(hdr, sizeof hdr, "KEY %d\n", part));
        comp_write(p->fd, (const char *)s, (size_t)part);
        s += part;
        n -= part;
    }
}

/* The panel has the keys, and its helper is not there: the shell ended and a
 * new one is started.  What is typed now is for that one. */
#define START_WAIT 500

    static int
panel_starting(void)
{
    comp_panel_T *p = focus_panel;

    return p != NULL && p->mode == PANEL_INPUT && p->fd == NO_SOCK
        && panel_painted(p)
        && (p->pid != 0 || (p->ended != 0 && since(p->ended) < START_WAIT));
}

/* The panel that gets the keys, NULL when the editor gets them. */
    static comp_panel_T *
input_panel(void)
{
    comp_panel_T *p = focus_panel;

    return p != NULL && p->mode == PANEL_INPUT && p->fd != NO_SOCK
        && panel_painted(p) ? p : NULL;
}

    static void
leave_input(comp_panel_T *p)
{
    p->mode = PANEL_STANDARD;
    /* Keep painting until the editor has the text. */
    p->handover = 1;
    overlay_dirty = 1;
    send_editor(p->leave);
    copy_send(p, 1);
}

/* Names of keys that are not characters, as Vim has them. */
#define KEY_NAMED 0x200000
static const struct
{
    const char  *name;
    char        final;
    int         number;		/* for "~" */
} key_names[] = {
    { "Up", 'A', 0 }, { "Down", 'B', 0 }, { "Right", 'C', 0 },
    { "Left", 'D', 0 }, { "Home", 'H', 1 }, { "End", 'F', 4 },
    { "Insert", 0, 2 }, { "Del", 0, 3 }, { "PageUp", 0, 5 },
    { "PageDown", 0, 6 }, { "F1", 'P', 11 }, { "F2", 'Q', 12 },
    { "F3", 'R', 13 }, { "F4", 'S', 14 }, { "F5", 0, 15 }, { "F6", 0, 17 },
    { "F7", 0, 18 }, { "F8", 0, 19 }, { "F9", 0, 20 }, { "F10", 0, 21 },
    { "F11", 0, 23 }, { "F12", 0, 24 }
};
#define KEY_NAMES ((int)(sizeof key_names / sizeof key_names[0]))

#define KMOD_SHIFT 1
#define KMOD_ALT   2
#define KMOD_CTRL  4

/* Keys that leave Input Mode, besides the ones that always do.  The second
 * list has keys that the editor gets then: they open the Commit Dialog, and
 * CTRL-` goes to the Built-In Terminal or hides it. */
#define USER_KEYS 16
typedef struct
{
    int n;
    int code[USER_KEYS];
    int mod[USER_KEYS];
} comp_keys_T;
static comp_keys_T leave_keys;
static comp_keys_T editor_keys;

/* Terminals have more than one way to report some keys with CTRL. */
    static void
normal_key(int *code, int mod)
{
    if ((mod & KMOD_CTRL) == 0)
        return;
    if (*code >= 'A' && *code <= 'Z')
        *code += 'a' - 'A';
    else if (*code == ' ')
        *code = '@';
}

    static int
same_name(const char *a, const char *b)
{
    for (; *a != '\0' && *b != '\0'; ++a, ++b)
        if ((*a | 0x20) != (*b | 0x20))
            return 0;
    return *a == *b;
}

/* "<C-g> <S-F5>": the names of keys, separated by a space. */
    static void
set_user_keys(comp_keys_T *keys, char *s)
{
    keys->n = 0;
    while (*s != '\0' && keys->n < USER_KEYS)
    {
        char name[32];
        int len = (int)strcspn(s, " ");
        int code = 0, mod = 0;
        char *n = name;
        int i;

        if (len > 2 && len < (int)sizeof name && s[0] == '<'
                && s[len - 1] == '>')
        {
            memcpy(name, s + 1, (size_t)(len - 2));
            name[len - 2] = '\0';
            while (n[0] != '\0' && n[1] == '-' && n[2] != '\0')
            {
                int c = n[0] | 0x20;

                mod |= c == 's' ? KMOD_SHIFT : c == 'c' ? KMOD_CTRL
                    : c == 'm' || c == 'a' ? KMOD_ALT : 0;
                n += 2;
            }
            if (n[1] == '\0')
                code = (unsigned char)n[0];
            else if (same_name(n, "Esc"))
                code = 0x1b;
            else if (same_name(n, "Tab"))
                code = '\t';
            else if (same_name(n, "CR"))
                code = '\r';
            else if (same_name(n, "BS"))
                code = 0x7f;
            else if (same_name(n, "Space"))
                code = ' ';
            else if (same_name(n, "Bslash"))
                code = '\\';
            else
                for (i = 0; i < KEY_NAMES; ++i)
                    if (same_name(n, key_names[i].name))
                        code = KEY_NAMED + i;
            normal_key(&code, mod);
        }
        /* Not a key that types text. */
        if (code >= KEY_NAMED || (code != 0 && (code < 0x20 || code == 0x7f
                        || (mod & (KMOD_CTRL | KMOD_ALT)) != 0)))
        {
            keys->code[keys->n] = code;
            keys->mod[keys->n++] = mod;
        }
        s += len;
        while (*s == ' ')
            ++s;
    }
}

/* Get the key and the modifiers of one token.  Returns 0 for other things,
 * -1 when the key is released. */
    static int
token_key(const unsigned char *s, int n, int *code, int *mod)
{
    int got = avim_key_decode(s, n, code, mod);
    int final, number = 0, m = 0, i;

    if (got != 0)
        return got;
    if (n < 2 || s[0] != 0x1b)
        return 0;
    if (n == 2)
    {
        got = avim_key_decode(s + 1, 1, code, mod);
        if (got == 0)
            *mod = 0;
        if (got == 0)
            *code = s[1];
        *mod |= KMOD_ALT;
        return 1;
    }
    final = s[n - 1];
    if (s[1] == '[')
        (void)sscanf((const char *)s + 2, "%d;%d", &number, &m);
    else if (s[1] != 'O' || n != 3)
        return 0;
    for (i = 0; i < KEY_NAMES; ++i)
        if (final == '~' ? key_names[i].number == number
                : key_names[i].final == final)
        {
            *code = KEY_NAMED + i;
            *mod = m > 0 ? (m - 1) & 7 : 0;
            return 1;
        }
    return 0;
}

    static int
has_key(const comp_keys_T *keys, int code, int mod)
{
    int i;

    for (i = 0; i < keys->n; ++i)
        if (keys->code[i] == code && keys->mod[i] == mod)
            return 1;
    return 0;
}

    static int
is_leave_key(int code, int mod)
{
    return (code == ']' && mod == KMOD_CTRL)
        || (code == 0x1b && (mod == KMOD_SHIFT || mod == KMOD_CTRL))
        || has_key(&leave_keys, code, mod);
}

/* Give a mouse event to the helper of "p", at its place in the window. */
    static void
send_mouse(comp_panel_T *p, int btn, int row, int col, int press)
{
    char seq[64];
    int n;

    row -= p->row - 1;
    col -= p->col - 1;
    row = row < 1 ? 1 : row > p->h ? p->h : row;
    col = col < 1 ? 1 : col > p->w ? p->w : col;
    n = snprintf(seq, sizeof seq, "\033[<%d;%d;%d%c", btn, col, row,
            press ? 'M' : 'm');
    send_helper_keys(p, (unsigned char *)seq, n);
}

/*
 * Give the mouse event "s" to who it is for: the helper that has the keys
 * when it is in its window, the editor otherwise.
 */
    static void
route_mouse(comp_panel_T *input, const unsigned char *s, int n)
{
    int btn = 0, col = 0, row = 0, press = 0, kind = 0;
    comp_panel_T *p = input;
    int wheel, move;

    if (mouse_seq(s, n, &btn, &col, &row, &press, &kind) <= 0)
        return;
    if (kind != 1)
    {
        /* The old encodings do not tell which button is released. */
        btn -= 32;
        press = (btn & 0x40) != 0 || (btn & 3) != 3 || (btn & 0x20) != 0;
        if (!press)
            btn = (btn & ~3) | mouse_button;
    }
    wheel = (btn & 0x40) != 0;
    move = (btn & 0x20) != 0;
    if (!wheel && !move && press)
        mouse_button = btn & 3;
    if (wheel)
    {
        /* The wheel scrolls the panel under the pointer. */
        FOR_PANELS(p)
            if (in_hole(p, row, col) && p->fd != NO_SOCK && panel_painted(p)
                    && !cell_covered(row, col)
                    && (p->mode == PANEL_INPUT || p == shell_panel))
            {
                send_mouse(p, btn, row, col, press);
                return;
            }
        p = NULL;
    }
    else if (mouse_grab != NULL)
    {
        p = mouse_grab == input ? input : NULL;
        if (!move)
            mouse_grab = NULL;
    }
    else if (p != NULL && (!in_hole(p, row, col) || cell_covered(row, col)))
        p = NULL;
    else if (p != NULL && !move && press)
        mouse_grab = p;
    if (p != NULL)
        send_mouse(p, btn, row, col, press);
    else
        queue_editor(s, n);
}

/* No panel has the keys: the editor gets them as they are.  Only the wheel
 * may still be for a panel. */
    static void
keys_to_editor(const unsigned char *s, int n)
{
    int from = 0;
    int i = 0;

    while (i < n)
    {
        int type = 0;
        int len;

        if (s[i] != 0x1b || i + 2 >= n || s[i + 1] != '['
                || (s[i + 2] != '<' && s[i + 2] != 'M')
                || (len = avim_key_token(s + i, n - i, &type)) == 0
                || type != AVIM_TOK_MOUSE)
        {
            ++i;
            continue;
        }
        queue_editor(s + from, i - from);
        route_mouse(NULL, s + i, len);
        i += len;
        from = i;
    }
    queue_editor(s + from, n - from);
}

/* How long to wait for the rest of an escape sequence.  Escape itself has to
 * be quick. */
    static long
key_wait(void)
{
    return key_len == 1 ? 30 : 250;
}

/* A bracketed paste ends with this. */
#define PASTE_END "\033[201~"

/*
 * Give the keys in "key_buf" to who they are for.  "late" is set when the
 * rest of an incomplete sequence did not come.
 */
    static void
route_keys(int late)
{
    int i = 0;

    if (key_hold || panel_starting())
        return;
    while (i < key_len)
    {
        comp_panel_T *p = input_panel();
        const unsigned char *s = key_buf + i;
        int left = key_len - i;
        int type = AVIM_TOK_TEXT;
        int len, code = 0, mod = 0, got = 0;

        if (p == NULL)
        {
            key_paste = 0;
            key_slash_len = 0;
            keys_to_editor(s, left);
            i = key_len;
            break;
        }
        if (key_paste)
        {
            for (len = 0; len < left; ++len)
                if (s[len] == 0x1b && memcmp(s + len, PASTE_END,
                            (size_t)(left - len < 6 ? left - len : 6)) == 0)
                    break;
            if (left - len >= 6)
            {
                len += 6;
                key_paste = 0;
            }
            else if (late)
                len = left;
            if (len == 0)
                break;
            send_helper_keys(p, s, len);
            i += len;
            continue;
        }
        len = avim_key_token(s, left, &type);
        if (len == 0)
        {
            if (!late)
                break;
            len = left;
            type = left == 1 ? AVIM_TOK_ESC : AVIM_TOK_TEXT;
        }
        i += len;
        if (type == AVIM_TOK_REPLY)
        {
            queue_editor(s, len);
            continue;
        }
        if (type == AVIM_TOK_MOUSE)
        {
            route_mouse(p, s, len);
            continue;
        }
        if (type == AVIM_TOK_FOCUS)
        {
            queue_editor(s, len);
            send_helper_keys(p, s, len);
            continue;
        }
        if (type == AVIM_TOK_PASTE)
            key_paste = s[4] == '0';
        else if (type == AVIM_TOK_ESC || type == AVIM_TOK_CTRL
                || type == AVIM_TOK_KEY)
        {
            got = token_key(s, len, &code, &mod);
            normal_key(&code, mod);
        }

        if (key_slash_len > 0)
        {
            if (got < 0)
                continue;
            if (got > 0 && code == 'n' && mod == KMOD_CTRL)
            {
                key_slash_len = 0;
                leave_input(p);
                continue;
            }
            send_helper_keys(p, key_slash, key_slash_len);
            key_slash_len = 0;
        }
        if (got > 0 && (is_leave_key(code, mod)
                    /* Escape is for the Agent, a shell can do without. */
                    || (p == shell_panel && code == 0x1b && mod == 0)))
        {
            leave_input(p);
            continue;
        }
        if (got > 0 && has_key(&editor_keys, code, mod))
        {
            /* CTRL-` hides the shell, but only when it was typed in Input
             * Mode.  The editor cannot tell once that mode is left. */
            if (p == shell_panel && code == '`' && mod == KMOD_CTRL)
                send_editor("TERMKEY\n");
            leave_input(p);
            queue_editor(s, len);
            continue;
        }
        if (got > 0 && code == '\\' && mod == KMOD_CTRL
                && len <= (int)sizeof key_slash)
        {
            memcpy(key_slash, s, (size_t)len);
            key_slash_len = len;
            continue;
        }
        send_helper_keys(p, s, len);
    }
    if (i > 0)
    {
        memmove(key_buf, key_buf + i, (size_t)(key_len - i));
        key_len -= i;
    }
}

/* There is room for another read. */
    static int
keys_wanted(void)
{
    return key_len <= COMP_BUF && ed_keys_len == ed_keys_off;
}

    static void
keys_typed(const char *s, int n)
{
    if (n > (int)sizeof key_buf - key_len)
        n = (int)sizeof key_buf - key_len;
    memcpy(key_buf + key_len, s, (size_t)n);
    key_len += n;
    key_ms = now_ms();
    route_keys(0);
}

/* The editor has given back what was typed before Input Mode began. */
    static void
keys_returned(const char *s, int n)
{
    if (n > (int)sizeof key_buf - key_len)
        n = (int)sizeof key_buf - key_len;
    memmove(key_buf + n, key_buf, (size_t)key_len);
    memcpy(key_buf, s, (size_t)n);
    key_len += n;
    key_ms = now_ms();
    key_hold = 0;
    route_keys(0);
}

    static void
keys_check_time(void)
{
    if (key_hold && since(key_hold_ms) >= KEY_HOLD_MAX)
    {
        key_hold = 0;
        route_keys(0);
    }
    if (key_len > 0 && since(key_ms) >= key_wait())
        route_keys(1);
}

/*
 * Messages {{{1
 */
    static void
start_panel(comp_panel_T *p, int rows, int cols, const char *cmd)
{
    char rowsbuf[16], colsbuf[16];

    if (p->pid != 0)
        return;
    if (p->h > 0)
        rows = p->h;
    if (p->w > 0)
        cols = p->w;
    snprintf(rowsbuf, sizeof rowsbuf, "%d", rows > 0 ? rows : 24);
    snprintf(colsbuf, sizeof colsbuf, "%d", cols > 0 ? cols : 80);
    comp_setenv("AVIM_AGENT_ROWS", rowsbuf);
    comp_setenv("AVIM_AGENT_COLS", colsbuf);
    comp_setenv("AVIM_AGENT_CMD", cmd);
    comp_setenv("AVIM_HELPER_ROLE", p == shell_panel ? "shell" : "agent");
    p->gone = 0;
    p->pid = start_helper();
#ifdef _WIN32
    if (p->pid != 0)
        helper_proc[p - panels] = started_proc;
#endif
    comp_setenv("AVIM_AGENT_CMD", NULL);
    comp_setenv("AVIM_HELPER_ROLE", NULL);
    if (p->pid == 0)
    {
        char msg[32];

        snprintf(msg, sizeof msg, "%s 127\n", p->exited);
        send_editor(msg);
    }
}

/* The helper of "p" is finished.  The editor gets the last screen, it shows
 * why an agent ended. */
    static void
panel_ended(comp_panel_T *p, int status)
{
    char msg[64];

    if (p->fd != NO_SOCK)
        close_sock(p->fd);
    p->fd = NO_SOCK;
    p->line_len = 0;
    p->building = 0;
    p->pid = 0;
    p->gone = 0;
    p->ended = now_ms();
#ifdef _WIN32
    if (helper_proc[p - panels] != NULL)
        CloseHandle(helper_proc[p - panels]);
    helper_proc[p - panels] = NULL;
#endif
    copy_send(p, 1);
    snprintf(msg, sizeof msg, "%s %d\n", p->exited, status);
    send_editor(msg);
}

    static void
send_resize(comp_panel_T *p)
{
    char msg[64];

    if (p->fd != NO_SOCK && p->h > 0 && p->w > 0)
        comp_write(p->fd, msg, (size_t)snprintf(msg, sizeof msg,
                    "RESIZE %d %d\n", p->h, p->w));
}

    static void
panel_layout(comp_panel_T *p, const char *args)
{
    int h = p->h, w = p->w;

    if (sscanf(args, "%d %d %d %d %d", &p->row, &p->col, &p->h, &p->w,
                &p->show) == 5 && (p->h != h || p->w != w))
        send_resize(p);
    overlay_dirty = 1;
}

    static void
panel_mode(comp_panel_T *p, const char *arg)
{
    overlay_dirty = 1;
    if (strncmp(arg, "input", 5) == 0)
    {
        int seq = atoi(arg + 5);
        char msg[48];

        p->mode = PANEL_INPUT;
        if (seq > 0)
        {
            key_hold = 1;
            key_hold_ms = now_ms();
            snprintf(msg, sizeof msg, "%s %d\n", p->mode_ok, seq);
            send_editor(msg);
        }
    }
    else if (strcmp(arg, "overlay") == 0)
    {
        p->mode = PANEL_OVERLAY;
        /* It may be scrolled back. */
        comp_write(p->fd, "BOTTOM\n", 7);
    }
    else if (strcmp(arg, "standard") == 0)
    {
        if (p->mode != PANEL_STANDARD && p->show)
            p->handover = 1;
        p->mode = PANEL_STANDARD;
        copy_send(p, 1);
        return;
    }
    p->handover = 0;
}

    static void
set_popups(char *s)
{
    int n = 0, used = 0;
    int i;

    popup_n = 0;
    overlay_dirty = 1;
    if (sscanf(s, "%d%n", &n, &used) < 1)
        return;
    s += used;
    for (i = 0; i < n && popup_n < COMP_POPUPS; ++i)
    {
        int *rect = popup_rect[popup_n];

        used = 0;
        if (sscanf(s, " %d %d %d %d%n", &rect[0], &rect[1], &rect[2],
                    &rect[3], &used) < 4 || used <= 0)
            break;
        s += used;
        if (rect[2] > 0 && rect[3] > 0)
            ++popup_n;
    }
}

/* Where the server for another device is, for the helper of the Agent. */
static char remote_line[160];

/* Bytes that follow a KEYAGENT or KEYSHELL line. */
static char ed_back[COMP_BUF];
static int ed_back_need = 0;
static int ed_back_got = 0;

    static void
handle_editor_line(char *line)
{
    int rows = 0, cols = 0, used = 0;

    if (strncmp(line, "KEYAGENT ", 9) == 0
            || strncmp(line, "KEYSHELL ", 9) == 0)
    {
        ed_back_need = atoi(line + 9);
        ed_back_got = 0;
        if (ed_back_need > COMP_BUF)
            ed_back_need = COMP_BUF;
        if (ed_back_need <= 0)
            keys_returned("", 0);
    }
    else if (strncmp(line, "CURSOR ", 7) == 0)
    {
        cursor_hidden = strcmp(line + 7, "hide") == 0;
        overlay_dirty = 1;
    }
    else if (strncmp(line, "POPUPS ", 7) == 0)
        set_popups(line + 7);
    else if (strncmp(line, "MESSAGES ", 9) == 0)
    {
        messages_shown = atoi(line + 9);
        overlay_dirty = 1;
    }
    else if (strncmp(line, "LAYOUT ", 7) == 0)
        panel_layout(agent_panel, line + 7);
    else if (strncmp(line, "LAYOUTSHELL ", 12) == 0)
        panel_layout(shell_panel, line + 12);
    else if (strncmp(line, "MODE ", 5) == 0)
        panel_mode(agent_panel, line + 5);
    else if (strncmp(line, "MODESHELL ", 10) == 0)
        panel_mode(shell_panel, line + 10);
    else if (strncmp(line, "FOCUS ", 6) == 0)
    {
        focus_panel = strcmp(line + 6, "main") == 0 ? agent_panel
            : strcmp(line + 6, "term") == 0 ? shell_panel : NULL;
        /* The same cells are painted again, in color or in grey. */
        overlay_dirty = 1;
    }
    else if (strcmp(line, "SHADOWOK") == 0
            || strcmp(line, "SHELLSHADOWOK") == 0)
    {
        comp_panel_T *p = line[1] == 'H' && line[2] == 'E' ? shell_panel
            : agent_panel;

        p->copy_wait = 0;
        p->handover = 0;
        overlay_dirty = 1;
    }
    else if (strncmp(line, "LEAVEKEYS ", 10) == 0)
        set_user_keys(&leave_keys, line + 10);
    else if (strncmp(line, "EDITORKEYS ", 11) == 0)
        set_user_keys(&editor_keys, line + 11);
    else if (sscanf(line, "STARTSHELL %d %d", &rows, &cols) == 2)
        start_panel(shell_panel, rows, cols, "");
    else if (sscanf(line, "START %d %d%n", &rows, &cols, &used) == 2)
        start_panel(agent_panel, rows, cols,
                line[used] == ' ' ? line + used + 1 : "");
    else if (strncmp(line, "REMOTE ", 7) == 0)
    {
        /* Also for an agent that is started later. */
        snprintf(remote_line, sizeof remote_line, "%s\n", line);
        if (agent_panel->fd != NO_SOCK)
            comp_write(agent_panel->fd, remote_line, strlen(remote_line));
    }
    else if (strcmp(line, "STOP") == 0)
        comp_write(agent_panel->fd, "STOP\n", 5);
    else if (strcmp(line, "STOPSHELL") == 0)
        comp_write(shell_panel->fd, "STOP\n", 5);
}

    static void
handle_helper_line(comp_panel_T *p, char *line)
{
    int a = 0, b = 0, c = 1, used = 0;

    if (sscanf(line, "ROW %d%n", &a, &used) == 1)
    {
        if (a >= 0 && a < p->nrows && line[used] == ' ')
            avim_row_decode(line + used + 1, p->cells + a * p->ncols,
                    p->ncols);
    }
    else if (sscanf(line, "BEGINFRAME %d %d", &a, &b) == 2)
    {
        if (a < 1 || b < 1 || a > 5000 || b > 5000)
            return;
        if (a != p->nrows || b != p->ncols)
        {
            avim_cell_T *grown = realloc(p->cells,
                    (size_t)a * (size_t)b * sizeof *grown);
            int i;

            if (grown == NULL)
                return;
            p->cells = grown;
            p->nrows = a;
            p->ncols = b;
            for (i = 0; i < a * b; ++i)
                avim_cell_blank(grown + i);
        }
        p->building = 1;
    }
    else if (sscanf(line, "CURSOR %d %d %d", &a, &b, &c) >= 2)
    {
        p->cur_row = a < 0 ? 0 : a;
        p->cur_col = b < 0 ? 0 : b;
        p->cur_vis = c;
        overlay_dirty = 1;
    }
    else if (strcmp(line, "ENDFRAME") == 0)
    {
        p->building = 0;
        p->copy_due = 1;
        overlay_dirty = 1;
    }
    else if (strcmp(line, "BELL") == 0)
    {
        static long last = 0;

        if (last == 0 || since(last) >= 200)
        {
            last = now_ms();
            send_editor(p == agent_panel ? "BELL agent\n" : "BELL\n");
        }
    }
    else if (sscanf(line, "BUSY %d", &a) == 1)
    {
        if (p == agent_panel)
            send_editor(a != 0 ? "BUSY 1\n" : "BUSY 0\n");
    }
    else if (sscanf(line, "EXIT %d", &a) == 1)
        panel_ended(p, a);
}

static char *ed_line = NULL;
static size_t ed_line_len = 0;
static size_t ed_line_size = 0;

/* Bytes from the editor ("p" is NULL) or from a helper. */
    static void
feed_client(comp_panel_T *p, const char *buf, int n)
{
    char **line = p != NULL ? &p->line : &ed_line;
    size_t *len = p != NULL ? &p->line_len : &ed_line_len;
    size_t *size = p != NULL ? &p->line_size : &ed_line_size;
    int i = 0;

    while (i < n)
    {
        const char *nl;
        size_t part;

        if (p == NULL && ed_back_need > 0)
        {
            ed_back[ed_back_got++] = buf[i++];
            if (ed_back_got >= ed_back_need)
            {
                ed_back_need = 0;
                keys_returned(ed_back, ed_back_got);
            }
            continue;
        }
        nl = memchr(buf + i, '\n', (size_t)(n - i));
        part = nl != NULL ? (size_t)(nl - (buf + i)) : (size_t)(n - i);
        if (*len + part + 1 > *size)
        {
            size_t want = (*len + part + 1) * 2;
            char *grown = realloc(*line, want);

            if (grown == NULL)
                return;
            *line = grown;
            *size = want;
        }
        memcpy(*line + *len, buf + i, part);
        *len += part;
        i += (int)part;
        if (nl == NULL)
            break;
        ++i;
        (*line)[*len] = '\0';
        *len = 0;
        if (p == NULL)
            handle_editor_line(*line);
        else
        {
            handle_helper_line(p, *line);
            if (p->fd == NO_SOCK)
                return;
        }
    }
}

    static void
read_editor(void)
{
    char buf[4096];
    int n;

    while (editor_fd != NO_SOCK)
    {
        n = sock_read(editor_fd, buf, sizeof buf);
        if (n == 0)
            return;
        if (n < 0)
        {
            close_sock(editor_fd);
            editor_fd = NO_SOCK;
            return;
        }
        feed_client(NULL, buf, n);
    }
}

    static void
read_helper(comp_panel_T *p)
{
    char buf[16384];
    int n;

    while (p->fd != NO_SOCK)
    {
        n = sock_read(p->fd, buf, sizeof buf);
        if (n == 0)
            return;
        if (n < 0)
        {
            /* It ends without a word: it was killed. */
            panel_ended(p, 1);
            return;
        }
        feed_client(p, buf, n);
    }
}

/* Connections that did not say who they are yet. */
#define COMP_PENDING 4
static comp_sock_T pending_fd[COMP_PENDING] = {
    NO_SOCK, NO_SOCK, NO_SOCK, NO_SOCK
};
static char pending_line[COMP_PENDING][128];
static int pending_len[COMP_PENDING];

    static void
accept_client(void)
{
    comp_sock_T fd = accept(listen_fd, NULL, NULL);
    int i;

    if (fd == NO_SOCK)
        return;
    for (i = 0; i < COMP_PENDING; ++i)
        if (pending_fd[i] == NO_SOCK)
        {
            sock_setup(fd);
            pending_fd[i] = fd;
            pending_len[i] = 0;
            return;
        }
    close_sock(fd);
}

/* Whether "line" says HELLO as "who", with the right token. */
    static int
hello_ok(const char *line, const char *who)
{
    size_t n = strlen(who);

    return strncmp(line, "HELLO ", 6) == 0
        && strncmp(line + 6, who, n) == 0 && line[6 + n] == ' '
        && strcmp(line + 7 + n, comp_token) == 0;
}

    static void
read_pending(int idx)
{
    comp_sock_T fd = pending_fd[idx];
    char *line = pending_line[idx];
    char c;
    int n;
    comp_panel_T *p;

    /* One byte at a time, what follows the line is for somebody else. */
    while ((n = sock_read(fd, &c, 1)) > 0 && c != '\n')
        if (pending_len[idx] + 1 < (int)sizeof pending_line[idx])
            line[pending_len[idx]++] = c;
    if (n == 0)
        return;
    pending_fd[idx] = NO_SOCK;
    line[pending_len[idx]] = '\0';
    if (n > 0 && editor_fd == NO_SOCK && hello_ok(line, "editor"))
    {
        editor_fd = fd;
        read_editor();
        return;
    }
    if (n > 0)
        FOR_PANELS(p)
            if (p->fd == NO_SOCK && hello_ok(line, p->who))
            {
                p->fd = fd;
                p->line_len = 0;
                p->building = 0;
                /* Nothing of the one before it stays. */
                p->nrows = p->ncols = 0;
                send_resize(p);
                if (p == agent_panel && remote_line[0] != '\0')
                    comp_write(p->fd, remote_line, strlen(remote_line));
                read_helper(p);
                route_keys(0);
                return;
            }
    close_sock(fd);
}

    static void
read_pendings(void)
{
    int i;

    for (i = 0; i < COMP_PENDING; ++i)
        if (pending_fd[i] != NO_SOCK)
            read_pending(i);
}

/* A helper that was gone before it could connect. */
    static void
check_gone(void)
{
    comp_panel_T *p;

    FOR_PANELS(p)
        if (p->gone != 0 && p->fd == NO_SOCK && since(p->gone) >= 200)
            panel_ended(p, 127);
}

/* The time until something has to be done, at most "max" milliseconds. */
    static long
comp_timeout(long max)
{
    comp_panel_T *p;
    long left;

#define LEFT(ms, then) \
    do { \
        left = (ms) - since(then); \
        if (left < 0) \
            left = 0; \
        if (left < max) \
            max = left; \
    } while (0)

    if (key_hold)
        LEFT(KEY_HOLD_MAX, key_hold_ms);
    else if (key_len > 0 && panel_starting())
        max = max < 20 ? max : 20;
    else if (key_len > 0)
        LEFT(key_wait(), key_ms);
    if (overlay_dirty && ed_partial())
        LEFT(ED_PARTIAL_MAX, ed_ms);
    FOR_PANELS(p)
    {
        if (copy_wanted(p))
            LEFT(COPY_INTERVAL, p->copy_ms);
        if (p->gone != 0)
            LEFT(200, p->gone);
    }
#undef LEFT
    return max;
}

/* Paint what changed, when the editor is not in the middle of something. */
    static void
overlay_check(void)
{
    if (!overlay_dirty)
        return;
    if (ed_partial())
    {
        if (since(ed_ms) < ED_PARTIAL_MAX)
            return;
        ed_state = ED_GROUND;
        ed_utf8 = 0;
    }
    /* What the editor said before it drew this has to be known first. */
    read_editor();
    overlay_paint();
}

#ifndef _WIN32

/*
 * The main loop {{{1
 */
    static int
open_inner_pty(int *master, int *slave, int rows, int cols)
{
    int m, s;
    char *name;
    struct winsize ws;

    m = posix_openpt(O_RDWR | O_NOCTTY);
    if (m < 0)
        return -1;
    if (grantpt(m) != 0 || unlockpt(m) != 0)
    {
        close(m);
        return -1;
    }
    name = ptsname(m);
    if (name == NULL)
    {
        close(m);
        return -1;
    }
    s = open(name, O_RDWR | O_NOCTTY);
    if (s < 0)
    {
        close(m);
        return -1;
    }
    ws.ws_row = (unsigned short)rows;
    ws.ws_col = (unsigned short)cols;
    ws.ws_xpixel = 0;
    ws.ws_ypixel = 0;
    ioctl(m, TIOCSWINSZ, &ws);
    *master = m;
    *slave = s;
    return 0;
}

    static void
read_size(int *rows, int *cols)
{
    struct winsize ws;

    if (ioctl(STDIN_FILENO, TIOCGWINSZ, &ws) == 0
            && ws.ws_row > 0 && ws.ws_col > 0)
    {
        *rows = ws.ws_row;
        *cols = ws.ws_col;
    }
}

    static void
apply_size(int rows, int cols)
{
    struct winsize ws;

    if (inner_master < 0)
        return;
    ws.ws_row = (unsigned short)rows;
    ws.ws_col = (unsigned short)cols;
    ws.ws_xpixel = 0;
    ws.ws_ypixel = 0;
    ioctl(inner_master, TIOCSWINSZ, &ws);
    if (editor_pid > 1)
        kill(editor_pid, SIGWINCH);
}

    /* The inner pty has no foreground process group.  This process already
     * owns the outer terminal, and the editor stays in this group so a
     * session kill takes both.  With ISIG on (:sleep), the line discipline
     * drops VINTR.  Deliver that byte as SIGINT instead. */
    static void
deliver_editor_intr(char *buf, int *off, int *len)
{
    struct termios t;
    int r, w;
    cc_t vintr;

    if (*off >= *len || inner_master < 0)
        return;
    if (tcgetattr(inner_master, &t) != 0 || (t.c_lflag & ISIG) == 0)
        return;
    vintr = t.c_cc[VINTR];
#ifdef _POSIX_VDISABLE
    if (vintr == _POSIX_VDISABLE)
        return;
#endif
    w = *off;
    for (r = *off; r < *len; ++r)
    {
        if ((unsigned char)buf[r] == (unsigned char)vintr)
        {
            if (editor_pid > 1)
                kill(editor_pid, SIGINT);
            continue;
        }
        buf[w++] = buf[r];
    }
    *len = w;
    if (*off >= *len)
    {
        *off = 0;
        *len = 0;
    }
}

    static int
write_some(int fd, char *buf, int *off, int *len)
{
    while (*off < *len)
    {
        ssize_t n = write(fd, buf + *off, (size_t)(*len - *off));

        if (n < 0)
        {
            if (errno == EINTR)
                continue;
            if (errno == EAGAIN || errno == EWOULDBLOCK)
                return 0;
            return -1;
        }
        if (n == 0)
            return -1;
        *off += (int)n;
    }
    *off = 0;
    *len = 0;
    return 0;
}

/* Write what the terminal takes now.  Returns 0 when that is all, 1 when some
 * is left, -1 on an error. */
    static int
paint_write(void)
{
    while (paint_off < paint_len)
    {
        ssize_t n = write(STDOUT_FILENO, paint_buf + paint_off,
                paint_len - paint_off);

        if (n < 0 && errno == EINTR)
            continue;
        if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK))
            return 1;
        if (n <= 0)
            return -1;
        paint_off += (size_t)n;
    }
    paint_off = paint_len = 0;
    return 0;
}

static char out_buf[COMP_BUF];	    /* output of the editor */
static int out_len = 0;
static int out_off = 0;

/*
 * Copy the output of the editor to the terminal, up to "max" bytes.  Returns
 * 0 when there is nothing left, 1 when there is more or when the terminal is
 * busy, -1 on an error.  "eof" is set when the editor closed its side.
 */
    static int
copy_output(size_t max, int *eof)
{
    size_t total = 0;

    for (;;)
    {
        ssize_t n;
        int busy = paint_write();

        if (busy != 0)
            return busy;
        if (out_len > 0)
        {
            if (write_some(STDOUT_FILENO, out_buf, &out_off, &out_len) < 0)
                return -1;
            if (out_len > 0)
                return 1;
        }
        if (*eof)
            return 0;
        if (total >= max)
            return 1;
        n = read(inner_master, out_buf, sizeof out_buf);
        if (n < 0 && errno == EINTR)
            continue;
        if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK))
            return 0;
        if (n <= 0)
        {
            *eof = 1;
            return 0;
        }
        out_len = (int)n;
        out_off = 0;
        total += (size_t)n;
        editor_output(out_buf, out_len);
    }
}

    static void
reap_children(int *status)
{
    comp_panel_T *p;
    int st = 0;
    pid_t w;

    while ((w = waitpid(-1, &st, WNOHANG)) > 0)
    {
        if (w == editor_pid)
        {
            if (WIFEXITED(st))
                *status = WEXITSTATUS(st);
            else if (WIFSIGNALED(st))
                *status = 128 + WTERMSIG(st);
            editor_pid = -1;
        }
        FOR_PANELS(p)
            if (p->pid == (long)w)
                p->gone = now_ms();
    }
}

    static void
comp_unix(int argc, char **argv)
{
    struct termios orig, raw;
    int raw_on = 0;
    int slave = -1;
    int rows = 24, cols = 80;
    char **eargv;
    int in_eof = 0, master_eof = 0;
    int status = 1;
    int wake_rd_wr[2];
    comp_panel_T *p;
    int i;

    if (!self_exe(argv[0]))
        exit(127);
    eargv = editor_argv(argc, argv);
    if (eargv == NULL)
        exit(127);

    read_size(&rows, &cols);
    screen_rows = rows;
    screen_cols = cols;
    (void)start_listen();
    if (open_inner_pty(&inner_master, &slave, rows, cols) != 0)
    {
        free(eargv);
        exit(127);
    }
    set_cloexec(inner_master);

    if (tcgetattr(STDIN_FILENO, &orig) == 0)
    {
        raw = orig;
        cfmakeraw(&raw);
        if (tcsetattr(STDIN_FILENO, TCSANOW, &raw) == 0)
            raw_on = 1;
    }
    set_nonblock(STDIN_FILENO);
    set_nonblock(STDOUT_FILENO);
    set_nonblock(inner_master);

    if (pipe(wake_rd_wr) == 0)
    {
        wake_rd = wake_rd_wr[0];
        wake_wr = wake_rd_wr[1];
        set_nonblock(wake_rd);
        set_nonblock(wake_wr);
        set_cloexec(wake_rd);
        set_cloexec(wake_wr);
    }
    set_sig(SIGWINCH, on_winch);
    set_sig(SIGTERM, on_term);
    set_sig(SIGHUP, on_term);
    set_sig(SIGINT, on_to_editor);
    set_sig(SIGQUIT, on_term);
    set_sig(SIGTSTP, on_to_editor);
    set_sig(SIGCHLD, on_chld);
    signal(SIGPIPE, SIG_IGN);

    editor_pid = fork();
    if (editor_pid < 0)
    {
        close(slave);
        close(inner_master);
        free(eargv);
        if (raw_on)
            tcsetattr(STDIN_FILENO, TCSANOW, &orig);
        exit(127);
    }
    if (editor_pid == 0)
    {
        /* Stay in the compositor process group.  The parent kills that
         * group when the session ends. */
        (void)ioctl(slave, TIOCSCTTY, 0);
        (void)dup2(slave, 0);
        (void)dup2(slave, 1);
        (void)dup2(slave, 2);
        if (slave > 2)
            close(slave);
        signal(SIGPIPE, SIG_DFL);
        execve(exe_path, eargv, environ);
        _exit(127);
    }
    close(slave);
    free(eargv);

    while (!got_term)
    {
        fd_set rf, wf;
        int maxfd = STDOUT_FILENO;
        int busy = paint_off < paint_len || out_off < out_len;
        struct timeval tv;
        long wait;

        if (got_winch)
        {
            got_winch = 0;
            read_size(&rows, &cols);
            screen_rows = rows;
            screen_cols = cols;
            apply_size(rows, cols);
            /* This is also how the parent asks for everything. */
            touch_all();
        }
        if (wake_rd >= 0)
        {
            char drain[32];

            while (read(wake_rd, drain, sizeof drain) > 0)
                ;
        }
        if (got_chld)
        {
            got_chld = 0;
            reap_children(&status);
        }
        if (editor_pid < 0)
            break;

        FD_ZERO(&rf);
        FD_ZERO(&wf);
#define WATCH(fd, set) \
        do { \
            FD_SET((fd), (set)); \
            if ((fd) > maxfd) \
                maxfd = (fd); \
        } while (0)
        if (!in_eof && keys_wanted())
            WATCH(STDIN_FILENO, &rf);
        if (ed_keys_len > ed_keys_off)
            WATCH(inner_master, &wf);
        if (busy)
            WATCH(STDOUT_FILENO, &wf);
        else if (!master_eof)
            WATCH(inner_master, &rf);
        if (wake_rd >= 0)
            WATCH(wake_rd, &rf);
        if (listen_fd >= 0)
            WATCH(listen_fd, &rf);
        if (editor_fd >= 0)
            WATCH(editor_fd, &rf);
        FOR_PANELS(p)
            if (p->fd >= 0)
                WATCH(p->fd, &rf);
        for (i = 0; i < COMP_PENDING; ++i)
            if (pending_fd[i] >= 0)
                WATCH(pending_fd[i], &rf);
#undef WATCH
        /* A signal wakes this up as well, unless there is no pipe. */
        wait = comp_timeout(wake_rd >= 0 ? 5000 : 200);
        tv.tv_sec = wait / 1000;
        tv.tv_usec = (int)(wait % 1000) * 1000;
        if (select(maxfd + 1, &rf, &wf, NULL, &tv) < 0)
        {
            if (errno == EINTR)
                continue;
            break;
        }

        if (listen_fd >= 0 && FD_ISSET(listen_fd, &rf))
            accept_client();
        read_pendings();
        read_editor();
        FOR_PANELS(p)
            read_helper(p);
        check_gone();

        if (!in_eof && FD_ISSET(STDIN_FILENO, &rf) && keys_wanted())
        {
            static char inbuf[COMP_BUF];
            ssize_t n = read(STDIN_FILENO, inbuf, sizeof inbuf);

            if (n > 0)
                keys_typed(inbuf, (int)n);
            else if (n == 0 || (errno != EINTR && errno != EAGAIN
                        && errno != EWOULDBLOCK))
                in_eof = 1;
        }
        keys_check_time();
        if (ed_keys_len > ed_keys_off)
        {
            deliver_editor_intr(ed_keys, &ed_keys_off, &ed_keys_len);
            if (ed_keys_len > ed_keys_off && write_some(inner_master, ed_keys,
                        &ed_keys_off, &ed_keys_len) < 0)
                in_eof = 1;
        }
        flush_copies();

        i = copy_output(1024 * 1024, &master_eof);
        if (i < 0)
            break;
        if (i == 0)
        {
            /* The editor is idle and the terminal has everything. */
            overlay_check();
            if (paint_write() < 0)
                break;
        }
        if (master_eof && in_eof)
            break;
    }

    /* What the editor wrote last. */
    for (i = 0; i < 100 && !got_term; ++i)
    {
        struct timeval tv;
        fd_set wf;

        if (copy_output(16 * 1024 * 1024, &master_eof) <= 0)
            break;
        FD_ZERO(&wf);
        FD_SET(STDOUT_FILENO, &wf);
        tv.tv_sec = 0;
        tv.tv_usec = 20000;
        (void)select(STDOUT_FILENO + 1, NULL, &wf, NULL, &tv);
    }

    if (editor_pid > 1)
    {
        int st = 0;
        int left = 50;
        pid_t w = 0;

        /* The editor can have SIGTERM postponed while it waits.  Do not
         * block here forever: the parent is already gone in that case. */
        kill(editor_pid, SIGTERM);
        while (left > 0)
        {
            w = waitpid(editor_pid, &st, WNOHANG);
            if (w == editor_pid || (w < 0 && errno != EINTR))
                break;
            {
                struct timeval tv;

                tv.tv_sec = 0;
                tv.tv_usec = 10000;
                select(0, NULL, NULL, NULL, &tv);
            }
            --left;
        }
        if (w != editor_pid)
        {
            kill(editor_pid, SIGKILL);
            while ((w = waitpid(editor_pid, &st, 0)) < 0 && errno == EINTR)
                ;
        }
        if (w == editor_pid && WIFEXITED(st))
            status = WEXITSTATUS(st);
        editor_pid = -1;
    }
    FOR_PANELS(p)
        if (p->pid > 1 && p->gone == 0)
            kill((pid_t)p->pid, SIGTERM);
    if (inner_master >= 0)
        close(inner_master);
    if (raw_on)
        tcsetattr(STDIN_FILENO, TCSANOW, &orig);
    exit(status);
}

#else /* _WIN32 */

/*
 * The main loop {{{1
 */
/*
 * A thread that reads a handle, because a pipe cannot be waited for, and
 * reading the console can block although it has events.
 */
typedef struct
{
    HANDLE          from;
    HANDLE          got;	/* there is something in "buf" */
    HANDLE          took;	/* "buf" can be used again */
    volatile DWORD  len;
    volatile int    closed;
    char            buf[COMP_BUF];
} comp_reader_T;

static comp_reader_T key_reader;
static comp_reader_T out_reader;

    static DWORD WINAPI
reader_main(LPVOID arg)
{
    comp_reader_T *r = arg;

    for (;;)
    {
        DWORD n = 0;

        if (!ReadFile(r->from, r->buf, sizeof r->buf, &n, NULL))
            break;
        if (n == 0)
        {
            if (r == &out_reader)
                break;
            Sleep(10);
            continue;
        }
        r->len = n;
        SetEvent(r->got);
        WaitForSingleObject(r->took, INFINITE);
    }
    r->closed = 1;
    SetEvent(r->got);
    return 0;
}

    static int
reader_start(comp_reader_T *r, HANDLE from)
{
    HANDLE thread;
    DWORD tid;

    r->from = from;
    r->got = CreateEvent(NULL, FALSE, FALSE, NULL);
    r->took = CreateEvent(NULL, FALSE, FALSE, NULL);
    if (r->got == NULL || r->took == NULL)
        return 0;
    thread = CreateThread(NULL, 0, reader_main, r, 0, &tid);
    if (thread == NULL)
        return 0;
    CloseHandle(thread);
    return 1;
}

/* The number of bytes in "buf", after waiting up to "wait" milliseconds.  Call
 * reader_done() when they are used. */
    static DWORD
reader_get(comp_reader_T *r, DWORD wait)
{
    if (r->len == 0 && WaitForSingleObject(r->got, wait) != WAIT_OBJECT_0)
        return 0;
    return r->len;
}

    static void
reader_done(comp_reader_T *r)
{
    r->len = 0;
    SetEvent(r->took);
}

    static void
paint_write(void)
{
    host_write(paint_buf, paint_len);
    paint_len = 0;
}

/* Copy the output of the editor to the terminal.  Returns 0 when there is no
 * more after waiting "wait" milliseconds. */
    static int
copy_output(DWORD wait)
{
    DWORD n = reader_get(&out_reader, wait);

    if (n == 0)
        return 0;
    editor_output(out_reader.buf, (int)n);
    paint_write();
    host_write(out_reader.buf, n);
    reader_done(&out_reader);
    return 1;
}

    static void
comp_win(int argc, char **argv)
{
    HANDLE in_r = NULL, in_w = NULL, out_r = NULL, out_w = NULL;
    COORD sz;
    STARTUPINFOEXA si;
    SIZE_T attr = 0;
    PROCESS_INFORMATION pi;
    SECURITY_ATTRIBUTES sa;
    char *cmd;
    DWORD in_mode = 0, out_mode = 0;
    int rows = 24, cols = 80;
    int status = 1;
    DWORD code = 1;
    comp_panel_T *p;
    int i;

    (void)argc;
    if (!self_exe(argv[0]) || !load_conpty())
        exit(127);

    host_in = GetStdHandle(STD_INPUT_HANDLE);
    host_out = GetStdHandle(STD_OUTPUT_HANDLE);
    GetConsoleMode(host_in, &in_mode);
    GetConsoleMode(host_out, &out_mode);
    SetConsoleMode(host_out, out_mode | ENABLE_VIRTUAL_TERMINAL_PROCESSING);
    if (!SetConsoleMode(host_in, ENABLE_WINDOW_INPUT | ENABLE_EXTENDED_FLAGS
                | ENABLE_VIRTUAL_TERMINAL_INPUT))
        SetConsoleMode(host_in, ENABLE_WINDOW_INPUT | ENABLE_EXTENDED_FLAGS);

    win_size(&rows, &cols);
    screen_rows = rows;
    screen_cols = cols;
    sock_event = CreateEvent(NULL, TRUE, FALSE, NULL);
    if (sock_event == NULL)
        exit(127);
    (void)start_listen();
    memset(&sa, 0, sizeof sa);
    sa.nLength = sizeof sa;
    sa.bInheritHandle = TRUE;
    if (!CreatePipe(&in_r, &in_w, &sa, 0) || !CreatePipe(&out_r, &out_w, &sa, 0))
        exit(127);
    SetHandleInformation(in_w, HANDLE_FLAG_INHERIT, 0);
    SetHandleInformation(out_r, HANDLE_FLAG_INHERIT, 0);
    sz.X = (SHORT)cols;
    sz.Y = (SHORT)rows;
    if (FAILED(pCreatePseudoConsole(sz, in_r, out_w, 0, &ed_hpc)))
        exit(127);
    CloseHandle(in_r);
    CloseHandle(out_w);
    ed_in = in_w;
    ed_out = out_r;

    cmd = editor_cmdline();
    if (cmd == NULL)
        exit(127);
    memset(&si, 0, sizeof si);
    si.StartupInfo.cb = sizeof si;
    InitializeProcThreadAttributeList(NULL, 1, 0, &attr);
    si.lpAttributeList = malloc(attr);
    if (si.lpAttributeList == NULL
            || !InitializeProcThreadAttributeList(si.lpAttributeList, 1, 0, &attr)
            || !UpdateProcThreadAttribute(si.lpAttributeList, 0,
                PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE, ed_hpc, sizeof ed_hpc,
                NULL, NULL))
        exit(127);
    memset(&pi, 0, sizeof pi);
    if (!CreateProcessA(exe_path, cmd, NULL, NULL, FALSE,
                EXTENDED_STARTUPINFO_PRESENT, NULL, NULL,
                &si.StartupInfo, &pi))
        exit(127);
    free(cmd);
    DeleteProcThreadAttributeList(si.lpAttributeList);
    free(si.lpAttributeList);
    CloseHandle(pi.hThread);
    editor_proc = pi.hProcess;
    if (!reader_start(&key_reader, host_in)
            || !reader_start(&out_reader, ed_out))
        exit(127);

    while (WaitForSingleObject(editor_proc, 0) != WAIT_OBJECT_0)
    {
        int nr = rows, nc = cols;
        HANDLE waits[4];
        DWORD nwaits = 0;
        DWORD n;

        /* The console does not tell when its size changes. */
        win_size(&nr, &nc);
        if (nr != rows || nc != cols)
        {
            rows = nr;
            cols = nc;
            screen_rows = rows;
            screen_cols = cols;
            sz.X = (SHORT)cols;
            sz.Y = (SHORT)rows;
            pResizePseudoConsole(ed_hpc, sz);
            touch_all();
        }

        waits[nwaits++] = editor_proc;
        waits[nwaits++] = sock_event;
        if (!out_reader.closed)
            waits[nwaits++] = out_reader.got;
        if (!key_reader.closed && key_reader.len == 0)
            waits[nwaits++] = key_reader.got;
        (void)WaitForMultipleObjects(nwaits, waits, FALSE,
                (DWORD)comp_timeout(100));
        /* The wait took the event of a reader, "len" tells which one. */

        ResetEvent(sock_event);
        if (listen_fd != NO_SOCK)
            accept_client();
        read_pendings();
        read_editor();
        FOR_PANELS(p)
        {
            HANDLE proc = helper_proc[p - panels];

            if (proc != NULL && p->gone == 0
                    && WaitForSingleObject(proc, 0) == WAIT_OBJECT_0)
                p->gone = now_ms() | 1;
            read_helper(p);
        }
        check_gone();

        if (keys_wanted() && (n = reader_get(&key_reader, 0)) > 0)
        {
            keys_typed(key_reader.buf, (int)n);
            reader_done(&key_reader);
        }
        keys_check_time();
        if (ed_keys_len > ed_keys_off)
        {
            DWORD wrote = 0;

            WriteFile(ed_in, ed_keys + ed_keys_off,
                    (DWORD)(ed_keys_len - ed_keys_off), &wrote, NULL);
            ed_keys_off = ed_keys_len = 0;
        }
        flush_copies();

        for (i = 0; i < 16 && copy_output(0); ++i)
            ;
        if (i < 16)
        {
            overlay_check();
            paint_write();
        }
    }

    while (copy_output(50))
        ;
    if (GetExitCodeProcess(editor_proc, &code))
        status = (int)code;
    FOR_PANELS(p)
        if (helper_proc[p - panels] != NULL)
            TerminateProcess(helper_proc[p - panels], 1);
    if (ed_hpc != NULL)
        pClosePseudoConsole(ed_hpc);
    if (ed_in != NULL)
        CloseHandle(ed_in);
    if (listen_fd != NO_SOCK)
        closesocket(listen_fd);
    SetConsoleMode(host_in, in_mode);
    SetConsoleMode(host_out, out_mode);
    exit(status);
}

#endif /* _WIN32 */

    void
avimcomp_run(int argc, char **argv)
{
#ifndef _WIN32
    comp_unix(argc, argv);
#else
    comp_win(argc, argv);
#endif
}
