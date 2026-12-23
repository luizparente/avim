/* vi:set ts=4 sw=4 et:
 *
 * aVim session compositor.
 *
 * The parent owns the host terminal.  Each session is this process on its
 * own pty.  The compositor starts the editor on an inner pty and copies
 * bytes both ways.  Keys, resize, and the editor frame stay as they are.
 * The editor stays in this process group, so closing the session ends both.
 */

#ifndef _WIN32
# define _GNU_SOURCE
#endif

#include "avimcomp.h"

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

/* The background of a helper panel, as avimagent.c sets it. */
#define HELPER_BG 0x16181dU

/*
 * The colors of one helper row, for the Standard Mode copy of a panel:
 * "col,len,fg,bg,attr;" for each run of cells.  "col" is a byte column from
 * one and "len" a byte count, as text properties take them.  "bg" is empty
 * for the background of the panel, so that the cursor line and a selection
 * still show there.  "attr" adds 1 for bold, 2 for italic and 4 for
 * underline.  "row" is a ROW line of the helper: cell_sgr() of avimagent.c
 * before every character.
 */
    static void
shadow_colors(const char *row, char *out, size_t outlen)
{
    const char *s = row;
    size_t used = 0;
    size_t col = 1;
    size_t start = 0;		/* zero: no run is open */
    size_t len = 0;
    unsigned run_fg = 0, run_bg = 0;
    int run_attr = 0;

    out[0] = '\0';
    for (;;)
    {
        unsigned fg = 0, bg = HELPER_BG;
        int attr = 0, reverse = 0;
        size_t n = 0;
        int blank = 0, same = 0, end;

        end = !(s[0] == '\033' && s[1] == '[');
        if (!end)
        {
            const char *p = s + 2;

            while (*p != '\0' && *p != 'm')
            {
                char *next;
                long v = strtol(p, &next, 10);

                if (next == p)
                    break;
                p = next;
                if (v == 1)
                    attr |= 1;
                else if (v == 3)
                    attr |= 2;
                else if (v == 4)
                    attr |= 4;
                else if (v == 7)
                    reverse = 1;
                else if (v == 38 || v == 48)
                {
                    unsigned r, g, b;
                    int skip = 0;

                    if (sscanf(p, ";2;%u;%u;%u%n", &r, &g, &b, &skip) < 3)
                        break;
                    p += skip;
                    if (v == 38)
                        fg = (r << 16) | (g << 8) | b;
                    else
                        bg = (r << 16) | (g << 8) | b;
                }
                if (*p == ';')
                    ++p;
            }
            if (*p == 'm')
                ++p;
            n = strcspn(p, "\033");
            blank = n == 1 && *p == ' ';
            s = p + n;
            if (reverse)
            {
                unsigned swap = fg;

                fg = bg;
                bg = swap;
            }
            /* The color of the text does not show on a blank cell. */
            same = start != 0 && bg == run_bg
                && ((fg == run_fg && attr == run_attr)
                        || (blank && ((attr | run_attr) & 4) == 0));
        }
        if (start != 0 && !same)
        {
            char bghex[8];
            char span[64];
            int m;

            bghex[0] = '\0';
            if (run_bg != HELPER_BG)
                snprintf(bghex, sizeof bghex, "%06x", run_bg);
            m = snprintf(span, sizeof span, "%u,%u,%06x,%s,%d;",
                    (unsigned)start, (unsigned)len, run_fg, bghex, run_attr);
            if (m < 0 || used + (size_t)m >= outlen)
                return;
            memcpy(out + used, span, (size_t)m + 1);
            used += (size_t)m;
            start = 0;
        }
        if (end)
            return;
        if (same)
            len += n;
        else if (!blank || bg != HELPER_BG || (attr & 4) != 0)
        {
            start = col;
            len = n;
            run_fg = fg;
            run_bg = bg;
            run_attr = attr;
        }
        col += n;
    }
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
static int listen_fd = -1;
static int editor_fd = -1;
static int agent_fd = -1;
static int shell_fd = -1;
static int pending_fd[4] = { -1, -1, -1, -1 };
static int pending_n = 0;
static int shell_esc_hold = 0;
static pid_t agent_pid = -1;
static pid_t shell_pid = -1;
static char comp_token[32];
static int hole_row = 1, hole_col = 1, hole_h = 0, hole_w = 0;
static int show_agent = 0;
static int input_mode = 0;
static int focus_main = 1;
static int overlay_on = 0;
static int overlay_dirty = 0;
static int shell_row = 1, shell_col = 1, shell_h = 0, shell_w = 0;
static int show_shell = 0;
static int shell_input = 0;
static int focus_term = 0;
static int shell_overlay = 0;
static int cursor_hidden = 0;
#define COMP_POPUPS 32
static int popup_n = 0;
static int popup_rect[COMP_POPUPS][4];
static int screen_rows = 24;
static int screen_cols = 80;
#define COMP_ROWS 256
#define COMP_LINE 32768
static char agent_rows[COMP_ROWS][COMP_LINE];
static int agent_nrows = 0;
static char agent_build[COMP_ROWS][COMP_LINE];
static int agent_build_nrows = 0;
static int agent_building = 0;
static char agent_text[COMP_ROWS][4096];
static int agent_cur_row = 0;
static int agent_cur_col = 0;
static int agent_cur_vis = 1;
static int agent_shadow_due = 0;
static long agent_shadow_ms = 0;
static char shell_rows[COMP_ROWS][COMP_LINE];
static int shell_nrows = 0;
static char shell_build[COMP_ROWS][COMP_LINE];
static int shell_build_nrows = 0;
static int shell_building = 0;
static char shell_text[COMP_ROWS][4096];
static int shell_cur_row = 0;
static int shell_cur_col = 0;
static int shell_cur_vis = 1;
static int shell_shadow_due = 0;
static long shell_shadow_ms = 0;
static char ed_line[COMP_LINE];
static int ed_line_len = 0;
static char ed_key_buf[COMP_BUF];
static int ed_key_need = 0;
static int ed_key_got = 0;
static int ed_key_shell = 0;
static char ag_line[COMP_LINE];
static int ag_line_len = 0;
static char sh_line[COMP_LINE];
static int sh_line_len = 0;
static char mouse_hold[64];
static int mouse_hold_len = 0;
static char pend_line[4][128];
static int pend_len[4];
static int host_esc = 0;

    static void
host_esc_feed(const char *s, int n)
{
    int i;

    for (i = 0; i < n; ++i)
    {
        unsigned char c = (unsigned char)s[i];

        switch (host_esc)
        {
        case 0:
            if (c == 0x1b)
                host_esc = 1;
            break;
        case 1:
            if (c == '[')
                host_esc = 2;
            else if (c == ']')
                host_esc = 3;
            else if (c == 'P' || c == 'X' || c == '^' || c == '_')
                host_esc = 5;
            else if (c == '(' || c == ')' || c == '*' || c == '+')
                host_esc = 7;
            else
                host_esc = 0;
            break;
        case 2:
            if (c >= 0x40 && c <= 0x7e)
                host_esc = 0;
            break;
        case 3:
            if (c == 0x07)
                host_esc = 0;
            else if (c == 0x1b)
                host_esc = 4;
            break;
        case 4:
            host_esc = (c == '\\') ? 0 : 3;
            break;
        case 5:
            if (c == 0x07)
                host_esc = 0;
            else if (c == 0x1b)
                host_esc = 6;
            break;
        case 6:
            host_esc = (c == '\\') ? 0 : 5;
            break;
        default:
            host_esc = 0;
            break;
        }
    }
}

    static void
note_host_written(char *buf, int before_off, int before_len,
        int after_off, int after_len)
{
    int n;

    if (after_len == 0)
        n = before_len - before_off;
    else
        n = after_off - before_off;
    if (n > 0)
        host_esc_feed(buf + before_off, n);
}

    static void
wake_loop(void)
{
    char b = 'w';

    if (wake_wr >= 0)
    {
        if (write(wake_wr, &b, 1) < 0)
        {
            return;
        }
    }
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

    static int
start_listen(void)
{
    struct sockaddr_in addr;
    socklen_t alen = sizeof addr;
    int fd;
    int port;

    fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0)
        return -1;
    memset(&addr, 0, sizeof addr);
    addr.sin_family = AF_INET;
    addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    addr.sin_port = 0;
    if (bind(fd, (struct sockaddr *)&addr, sizeof addr) != 0
            || listen(fd, 4) != 0
            || getsockname(fd, (struct sockaddr *)&addr, &alen) != 0)
    {
        close(fd);
        return -1;
    }
    port = ntohs(addr.sin_port);
    snprintf(comp_token, sizeof comp_token, "%ld%ld",
            (long)getpid(), (long)time(NULL));
    {
        char portbuf[16];

        snprintf(portbuf, sizeof portbuf, "%d", port);
        setenv("AVIM_COMP_PORT", portbuf, 1);
    }
    setenv("AVIM_COMP_TOKEN", comp_token, 1);
    set_nonblock(fd);
    listen_fd = fd;
    return port;
}

    static void
comp_write(int fd, const char *buf, size_t len)
{
    size_t off = 0;

    if (fd < 0 || len == 0)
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
                continue;
            }
            return;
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

    if (len == 0)
        return;
    while (off < len)
    {
        ssize_t n = write(STDOUT_FILENO, buf + off, len - off);

        if (n < 0)
        {
            if (errno == EINTR)
                continue;
            if (errno == EAGAIN || errno == EWOULDBLOCK)
            {
                fd_set wf;
                struct timeval tv;

                FD_ZERO(&wf);
                FD_SET(STDOUT_FILENO, &wf);
                tv.tv_sec = 0;
                tv.tv_usec = 50000;
                (void)select(STDOUT_FILENO + 1, NULL, &wf, NULL, &tv);
                continue;
            }
            return;
        }
        if (n == 0)
            return;
        off += (size_t)n;
    }
}

#define PAINT_BUF (256 * 1024)
#define HOST_PEND (512 * 1024)
static char paint_buf[PAINT_BUF];
static size_t paint_len = 0;
static char host_pend[HOST_PEND];
static int host_pend_len = 0;
static int host_pend_off = 0;

    static void
paint_flush(void)
{
    if (paint_len == 0)
        return;
    if (host_pend_off > 0)
    {
        if (host_pend_len > host_pend_off)
            memmove(host_pend, host_pend + host_pend_off,
                    (size_t)(host_pend_len - host_pend_off));
        host_pend_len -= host_pend_off;
        if (host_pend_len < 0)
            host_pend_len = 0;
        host_pend_off = 0;
    }
    if (host_pend_len + (int)paint_len > HOST_PEND)
    {
        host_write(host_pend, (size_t)host_pend_len);
        host_pend_len = 0;
        host_pend_off = 0;
    }
    memcpy(host_pend + host_pend_len, paint_buf, paint_len);
    host_pend_len += (int)paint_len;
    paint_len = 0;
}

    static void
paint_add(const char *s, size_t n)
{
    while (n > 0)
    {
        size_t room = PAINT_BUF - paint_len;
        size_t chunk = n < room ? n : room;

        memcpy(paint_buf + paint_len, s, chunk);
        paint_len += chunk;
        s += chunk;
        n -= chunk;
        if (paint_len == PAINT_BUF)
            paint_flush();
    }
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

    /* The helper sends 24-bit SGR.  Grey the foreground.  The background
     * stays, so an unfocused panel is the same color as the others. */
    static size_t
dim_color_sgr(const char *in, size_t inlen, char *out, size_t outlen)
{
    unsigned fr, fg, fb, br, bg, bb;
    const char *p;
    int fy, n;

    p = strstr(in, "38;2;");
    if (p != NULL && sscanf(p, "38;2;%u;%u;%u;48;2;%u;%u;%u",
                &fr, &fg, &fb, &br, &bg, &bb) == 6)
    {
        fy = 0x6c;
        n = snprintf(out, outlen, "%.*s38;2;%d;%d;%d;48;2;%u;%u;%um",
                (int)(p - in), in, fy, fy, fy, br, bg, bb);
        if (n > 0 && (size_t)n < outlen)
            return (size_t)n;
    }
    if (inlen >= outlen)
        return 0;
    memcpy(out, in, inlen);
    out[inlen] = '\0';
    return inlen;
}

    /* Paint one helper row, skipping cells a popup covers.  Each visible run
     * starts with a cursor move so the dialog drawn by the editor stays put.
     * "dim" greys the row: the panel does not have the cursor. */
    static void
overlay_row(int screen_row, int screen_col, const char *s, int maxcells,
        int dim)
{
    char seq[64];
    char sgr[96];
    char last[96];
    size_t sgr_len = 0;
    size_t last_len = 0;
    int cells = 0;
    int run = 0;

    last[0] = '\0';
    while (*s != '\0' && cells < maxcells)
    {
        if (s[0] == '\033' && s[1] == '[')
        {
            const char *p = s + 2;
            size_t n;

            while (*p != '\0' && (*p < '@' || *p > '~'))
                ++p;
            if (*p != '\0')
                ++p;
            n = (size_t)(p - s);
            if (n >= sizeof sgr)
                n = sizeof sgr - 1;
            memcpy(sgr, s, n);
            sgr[n] = '\0';
            if (dim)
            {
                char greyed[128];
                size_t gn = dim_color_sgr(sgr, n, greyed, sizeof greyed);

                if (gn > 0 && gn < sizeof sgr)
                {
                    memcpy(sgr, greyed, gn);
                    sgr[gn] = '\0';
                    n = gn;
                }
            }
            sgr_len = n;
            memcpy(last, sgr, n + 1);
            last_len = n;
            s = p;
            continue;
        }
        {
            unsigned char c = (unsigned char)*s;
            int n = 1;
            int i;
            int covered;

            if ((c & 0xe0) == 0xc0)
                n = 2;
            else if ((c & 0xf0) == 0xe0)
                n = 3;
            else if ((c & 0xf8) == 0xf0)
                n = 4;
            for (i = 1; i < n; ++i)
            {
                if (s[i] == '\0')
                {
                    n = i;
                    break;
                }
            }
            covered = cell_covered(screen_row, screen_col + cells);
            if (!covered)
            {
                if (!run)
                {
                    int cn = snprintf(seq, sizeof seq, "\033[%d;%dH",
                            screen_row, screen_col + cells);

                    if (cn > 0)
                        paint_add(seq, (size_t)cn);
                    run = 1;
                    if (sgr_len == 0 && last_len > 0)
                        paint_add(last, last_len);
                }
                if (sgr_len > 0)
                {
                    paint_add(sgr, sgr_len);
                    sgr_len = 0;
                }
                paint_add(s, (size_t)n);
            }
            else
            {
                run = 0;
                sgr_len = 0;
            }
            s += n;
            ++cells;
        }
    }
    while (cells < maxcells)
    {
        if (!cell_covered(screen_row, screen_col + cells))
        {
            if (!run)
            {
                int cn = snprintf(seq, sizeof seq, "\033[%d;%dH",
                        screen_row, screen_col + cells);

                if (cn > 0)
                    paint_add(seq, (size_t)cn);
                run = 1;
                if (last_len > 0)
                    paint_add(last, last_len);
            }
            paint_add(" ", 1);
        }
        else
            run = 0;
        ++cells;
    }
}

    static void
overlay_rect(int row, int col, int h, int w, char rows[][COMP_LINE], int nrows,
        int dim)
{
    int r;
    int maxw;

    if (h < 1 || w < 1)
        return;
    maxw = w;
    if (col + maxw - 1 > screen_cols)
        maxw = screen_cols - col + 1;
    if (maxw < 1)
        return;
    for (r = 0; r < h; ++r)
    {
        if (row + r > screen_rows)
            break;
        if (r < nrows)
            overlay_row(row + r, col, rows[r], maxw, dim);
        else
            overlay_row(row + r, col, "", maxw, dim);
    }
}

    static int
place_helper_cursor(void);

    static void
overlay_paint(void)
{
    int painted = 0;

    if (overlay_on && show_agent && hole_h > 0 && hole_w > 0)
    {
        if (!painted)
        {
            /* Hide before the first cursor move.  A terminal that ignores
             * synchronized updates would otherwise flash the cursor on every
             * row of the panel, and again on the saved editor cursor. */
            paint_add("\033[?25l", 6);
            paint_add("\033[?2026h", 8);
            paint_add("\0337", 2);
        }
        overlay_rect(hole_row, hole_col, hole_h, hole_w, agent_rows, agent_nrows,
                !focus_main);
        painted = 1;
    }
    if (shell_overlay && show_shell && shell_h > 0 && shell_w > 0)
    {
        if (!painted)
        {
            /* Hide before the first cursor move.  A terminal that ignores
             * synchronized updates would otherwise flash the cursor on every
             * row of the panel, and again on the saved editor cursor. */
            paint_add("\033[?25l", 6);
            paint_add("\033[?2026h", 8);
            paint_add("\0337", 2);
        }
        overlay_rect(shell_row, shell_col, shell_h, shell_w, shell_rows,
                shell_nrows, !focus_term);
        painted = 1;
    }
    if (painted)
    {
        paint_add("\033[0m\0338", 6);
        /* Standard Mode keeps the host cursor hidden.  The unfocused shell
         * still paints here, and showing the cursor after that paint would
         * undo the hide. */
        if (cursor_hidden)
            paint_add("\033[?25l", 6);
        else if (!place_helper_cursor() && popup_n == 0)
            paint_add("\033[?25h", 6);
        paint_add("\033[?2026l", 8);
        paint_flush();
    }
    else if (cursor_hidden)
    {
        /* The editor frame may have shown the cursor.  Hide it again after
         * that frame, including when no helper overlay is painted. */
        paint_add("\033[?25l", 6);
        paint_flush();
    }
}

    static int
place_helper_cursor(void)
{
    char seq[48];
    int row;
    int col;
    int vis;
    int n;

    if (cursor_hidden)
        return 0;
    if (overlay_on && show_agent && focus_main && hole_h > 0 && hole_w > 0)
    {
        row = hole_row + agent_cur_row;
        col = hole_col + agent_cur_col;
        vis = agent_cur_vis;
    }
    else if (shell_overlay && show_shell && focus_term
            && shell_h > 0 && shell_w > 0)
    {
        row = shell_row + shell_cur_row;
        col = shell_col + shell_cur_col;
        vis = shell_cur_vis;
    }
    else
        return 0;

    if (row < 1)
        row = 1;
    if (col < 1)
        col = 1;
    if (row > screen_rows)
        row = screen_rows;
    if (col > screen_cols)
        col = screen_cols;
    if (cell_covered(row, col))
        return 0;
    n = snprintf(seq, sizeof seq, "\033[%d;%dH", row, col);
    if (n > 0)
        paint_add(seq, (size_t)n);
    if (vis)
        paint_add("\033[?25h", 6);
    else
        paint_add("\033[?25l", 6);
    return 1;
}

    static void
send_agent_keys(char *buf, int len)
{
    char hdr[32];
    int n;

    if (agent_fd < 0 || len <= 0)
        return;
    n = snprintf(hdr, sizeof hdr, "KEY %d\n", len);
    comp_write(agent_fd, hdr, (size_t)n);
    comp_write(agent_fd, buf, (size_t)len);
}

    static void
send_agent_resize(void)
{
    char msg[64];
    int n;

    if (agent_fd < 0 || hole_h < 1 || hole_w < 1)
        return;
    n = snprintf(msg, sizeof msg, "RESIZE %d %d\n", hole_h, hole_w);
    comp_write(agent_fd, msg, (size_t)n);
}

    static void
send_shell_resize(void)
{
    char msg[64];
    int n;

    if (shell_fd < 0 || shell_h < 1 || shell_w < 1)
        return;
    n = snprintf(msg, sizeof msg, "RESIZE %d %d\n", shell_h, shell_w);
    comp_write(shell_fd, msg, (size_t)n);
}

    static void
send_shell_keys(char *buf, int len)
{
    char hdr[32];
    int n;

    if (shell_fd < 0 || len <= 0)
        return;
    n = snprintf(hdr, sizeof hdr, "KEY %d\n", len);
    comp_write(shell_fd, hdr, (size_t)n);
    comp_write(shell_fd, buf, (size_t)len);
}

    static void
dump_agent_shadow(void)
{
    int r;
    char msg[4200];
    static char colors[COMP_LINE];
    static char hlmsg[COMP_LINE + 32];
    int n;

    if (editor_fd < 0)
        return;
    comp_write(editor_fd, "BEGINSHADOW\n", 12);
    for (r = 0; r < agent_nrows; ++r)
    {
        n = snprintf(msg, sizeof msg, "SHADOW %d %s\n", r, agent_text[r]);
        comp_write(editor_fd, msg, (size_t)n);
        shadow_colors(agent_rows[r], colors, sizeof colors);
        n = snprintf(hlmsg, sizeof hlmsg, "SHADOWHL %d %s\n", r, colors);
        comp_write(editor_fd, hlmsg, (size_t)n);
    }
    comp_write(editor_fd, "ENDSHADOW\n", 10);
}

    static void
dump_shell_shadow(void)
{
    int r;
    char msg[4200];
    static char colors[COMP_LINE];
    static char hlmsg[COMP_LINE + 32];
    int n;

    if (editor_fd < 0)
        return;
    comp_write(editor_fd, "BEGINSHELL\n", 11);
    for (r = 0; r < shell_nrows; ++r)
    {
        n = snprintf(msg, sizeof msg, "SHELLTEXT %d %s\n", r, shell_text[r]);
        comp_write(editor_fd, msg, (size_t)n);
        shadow_colors(shell_rows[r], colors, sizeof colors);
        n = snprintf(hlmsg, sizeof hlmsg, "SHELLHL %d %s\n", r, colors);
        comp_write(editor_fd, hlmsg, (size_t)n);
    }
    comp_write(editor_fd, "ENDSHELL\n", 9);
}

    static long
now_ms(void)
{
    struct timeval tv;

    gettimeofday(&tv, NULL);
    return (long)tv.tv_sec * 1000 + tv.tv_usec / 1000;
}

    static void
flush_shadows(void)
{
    long now = now_ms();

    if (agent_shadow_due && !input_mode && now - agent_shadow_ms >= 30)
    {
        dump_agent_shadow();
        agent_shadow_due = 0;
        agent_shadow_ms = now;
    }
    if (shell_shadow_due && !shell_overlay && now - shell_shadow_ms >= 30)
    {
        dump_shell_shadow();
        shell_shadow_due = 0;
        shell_shadow_ms = now;
    }
}

    static void
spawn_agent(int rows, int cols, const char *cmd)
{
    char rowsbuf[16], colsbuf[16];

    if (agent_pid > 0)
        return;
    if (hole_h > 0)
        rows = hole_h;
    if (hole_w > 0)
        cols = hole_w;
    snprintf(rowsbuf, sizeof rowsbuf, "%d", rows > 0 ? rows : 24);
    snprintf(colsbuf, sizeof colsbuf, "%d", cols > 0 ? cols : 80);
    setenv("AVIM_AGENT_ROWS", rowsbuf, 1);
    setenv("AVIM_AGENT_COLS", colsbuf, 1);
    setenv("AVIM_AGENT_CMD", cmd != NULL ? cmd : "", 1);
    unsetenv("AVIM_HELPER_ROLE");
    agent_pid = fork();
    if (agent_pid == 0)
    {
        char *av[3];

        if (listen_fd >= 0)
            close(listen_fd);
        if (inner_master >= 0)
            close(inner_master);
        av[0] = exe_path;
        av[1] = "--avim-agent";
        av[2] = NULL;
        execve(exe_path, av, environ);
        _exit(127);
    }
}

    static void
spawn_shell(int rows, int cols)
{
    char rowsbuf[16], colsbuf[16];

    if (shell_pid > 0)
        return;
    if (shell_h > 0)
        rows = shell_h;
    if (shell_w > 0)
        cols = shell_w;
    snprintf(rowsbuf, sizeof rowsbuf, "%d", rows > 0 ? rows : 6);
    snprintf(colsbuf, sizeof colsbuf, "%d", cols > 0 ? cols : 80);
    setenv("AVIM_AGENT_ROWS", rowsbuf, 1);
    setenv("AVIM_AGENT_COLS", colsbuf, 1);
    setenv("AVIM_AGENT_CMD", "", 1);
    setenv("AVIM_HELPER_ROLE", "shell", 1);
    shell_pid = fork();
    if (shell_pid == 0)
    {
        char *av[3];

        if (listen_fd >= 0)
            close(listen_fd);
        if (inner_master >= 0)
            close(inner_master);
        av[0] = exe_path;
        av[1] = "--avim-agent";
        av[2] = NULL;
        execve(exe_path, av, environ);
        _exit(127);
    }
    unsetenv("AVIM_HELPER_ROLE");
}

    static int
in_hole(int row, int col, int hr, int hc, int hh, int hw)
{
    return hh > 0 && hw > 0
        && row >= hr && row < hr + hh
        && col >= hc && col < hc + hw;
}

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

    static int
encode_mouse(char *out, int outlen, int kind, int btn, int col, int row,
        int press)
{
    if (kind == 1)
        return snprintf(out, (size_t)outlen, "\033[<%d;%d;%d%c",
                btn, col, row, press ? 'M' : 'm');
    if (kind == 2)
    {
        if (outlen < 6)
            return 0;
        out[0] = 0x1b;
        out[1] = '[';
        out[2] = 'M';
        out[3] = (char)btn;
        out[4] = (char)(col + 32);
        out[5] = (char)(row + 32);
        return 6;
    }
    return snprintf(out, (size_t)outlen, "\033[%d;%d;%dM", btn, col, row);
}

    static void
queue_editor(char *dst, int *dn, char *src, int n)
{
    if (n <= 0)
        return;
    if (*dn + n > COMP_BUF)
        n = COMP_BUF - *dn;
    if (n <= 0)
        return;
    memcpy(dst + *dn, src, (size_t)n);
    *dn += n;
}

    static void
send_helper_keys(int shell, char *buf, int len)
{
    if (shell)
        send_shell_keys(buf, len);
    else
        send_agent_keys(buf, len);
}

    static void
route_mouse(int btn, int col, int row, int press, int kind,
        const char *raw, int rawlen, char *ed, int *edn)
{
    char seq[64];
    int n;
    int prow, pcol;

    if (overlay_on && show_agent && agent_fd >= 0
            && in_hole(row, col, hole_row, hole_col, hole_h, hole_w))
    {
        prow = row - hole_row + 1;
        pcol = col - hole_col + 1;
        n = encode_mouse(seq, (int)sizeof seq, kind, btn, pcol, prow, press);
        if (n > 0)
            send_agent_keys(seq, n);
        return;
    }
    if (shell_overlay && show_shell && shell_fd >= 0
            && in_hole(row, col, shell_row, shell_col, shell_h, shell_w))
    {
        prow = row - shell_row + 1;
        pcol = col - shell_col + 1;
        n = encode_mouse(seq, (int)sizeof seq, kind, btn, pcol, prow, press);
        if (n > 0)
            send_shell_keys(seq, n);
        return;
    }
    queue_editor(ed, edn, (char *)raw, rawlen);
}

    static char leave_hold[64];
    static int leave_hold_len = 0;

    /* CTRL-] leaves Input Mode.  Ghostty and other kitty-protocol terminals
     * send it as CSI u, and modifyOtherKeys sends CSI 27;5;29~.  Shift+Esc
     * and Ctrl+Esc are the same leave keys.  A bare ESC is not held here:
     * the shell treats that on its own, and the agent must receive it.
     * Returns the length, 0 when these bytes are not a leave key, or -1 when
     * the sequence is not finished. */
    static int
leave_key_len(const unsigned char *s, int n)
    {
        int i;

        if (n <= 0)
            return 0;
        if (s[0] == 0x1d)
            return 1;
        if (s[0] != 0x1b)
            return 0;
        if (n < 2)
            return -1;
        if (s[1] != '[')
            return 0;
        for (i = 2; i < n; ++i)
        {
            unsigned char c = s[i];

            if (c < 0x40 || c > 0x7e)
                continue;
            {
                int body = i - 2;

                if (c == 'u' && body >= 4
                        && (memcmp(s + 2, "93;5", 4) == 0
                            || memcmp(s + 2, "29;5", 4) == 0
                            || memcmp(s + 2, "27;2", 4) == 0
                            || memcmp(s + 2, "27;5", 4) == 0))
                {
                    char next = (body == 4) ? (char)c : (char)s[6];

                    if (body == 4 || next == ';' || next == ':')
                        return i + 1;
                }
                if (c == '~' && body == 7
                        && (memcmp(s + 2, "27;5;29", 7) == 0
                            || memcmp(s + 2, "27;5;93", 7) == 0
                            || memcmp(s + 2, "27;2;27", 7) == 0
                            || memcmp(s + 2, "27;5;27", 7) == 0))
                    return i + 1;
            }
            return 0;
        }
        return -1;
    }

    static void
leave_helper(int shell)
    {
        if (shell)
        {
            shell_input = 0;
            shell_overlay = 0;
            overlay_dirty = 1;
            dump_shell_shadow();
            if (editor_fd >= 0)
                comp_write(editor_fd, "LEAVESHELL\n", 11);
        }
        else
        {
            input_mode = 0;
            overlay_on = 0;
            overlay_dirty = 1;
            dump_agent_shadow();
            if (editor_fd >= 0)
                comp_write(editor_fd, "LEAVE\n", 6);
        }
    }

    static void
route_helper_keys(int shell, char *keys, int kn, char *ed, int *edn)
    {
        unsigned char buf[COMP_BUF + 64];
        int n = 0;
        int i = 0;
        int start = 0;

        if (leave_hold_len > 0)
        {
            memcpy(buf, leave_hold, (size_t)leave_hold_len);
            n = leave_hold_len;
            leave_hold_len = 0;
        }
        if (kn > 0 && n < (int)sizeof buf)
        {
            if (n + kn > (int)sizeof buf)
                kn = (int)sizeof buf - n;
            memcpy(buf + n, keys, (size_t)kn);
            n += kn;
        }
        while (i < n)
        {
            int L = leave_key_len(buf + i, n - i);

            if (L < 0 && n - i == 1 && buf[i] == 0x1b)
            {
                if (shell)
                {
                    if (i > start)
                        send_helper_keys(shell, (char *)buf + start, i - start);
                    shell_esc_hold = 1;
                    return;
                }
                L = 0;
            }
            if (L < 0)
            {
                if (i > start)
                    send_helper_keys(shell, (char *)buf + start, i - start);
                leave_hold_len = n - i;
                if (leave_hold_len > (int)sizeof leave_hold)
                    leave_hold_len = (int)sizeof leave_hold;
                memcpy(leave_hold, buf + i, (size_t)leave_hold_len);
                return;
            }
            if (L > 0)
            {
                if (i > start)
                    send_helper_keys(shell, (char *)buf + start, i - start);
                leave_helper(shell);
                i += L;
                start = i;
                continue;
            }
            ++i;
        }
        if (shell)
        {
            if (shell_input && n > start)
                send_shell_keys((char *)buf + start, n - start);
            else if (!shell_input && n > start)
                queue_editor(ed, edn, (char *)buf + start, n - start);
        }
        else
        {
            if (input_mode && n > start)
                send_agent_keys((char *)buf + start, n - start);
            else if (!input_mode && n > start)
                queue_editor(ed, edn, (char *)buf + start, n - start);
        }
    }

    static void
route_stdin(char *inbuf, int n, char *ed, int *edn)
{
    unsigned char buf[COMP_BUF + 64];
    int len = 0;
    int i = 0;
    int key0 = 0;
    int agent_keys = input_mode && focus_main && show_agent && agent_fd >= 0;
    int shell_keys = shell_input && focus_term && show_shell && shell_fd >= 0;
    int helper_keys = agent_keys || shell_keys;

    *edn = 0;
    if (mouse_hold_len > 0)
    {
        memcpy(buf, mouse_hold, (size_t)mouse_hold_len);
        len = mouse_hold_len;
        mouse_hold_len = 0;
    }
    if (shell_esc_hold && helper_keys && shell_keys)
    {
        buf[len++] = 0x1b;
        shell_esc_hold = 0;
    }
    if (n > 0)
    {
        memcpy(buf + len, inbuf, (size_t)n);
        len += n;
    }

    if (!helper_keys && !(overlay_on || shell_overlay))
    {
        queue_editor(ed, edn, (char *)buf, len);
        return;
    }

    while (i < len)
    {
        int btn = 0, col = 0, row = 0, press = 0, kind = 0;
        int mlen = mouse_seq(buf + i, len - i, &btn, &col, &row, &press, &kind);

        if (mlen < 0)
        {
            if (i > key0 && helper_keys)
                route_helper_keys(shell_keys, (char *)buf + key0, i - key0,
                        ed, edn);
            else if (i > key0)
                queue_editor(ed, edn, (char *)buf + key0, i - key0);
            mouse_hold_len = len - i;
            if (mouse_hold_len > (int)sizeof mouse_hold)
                mouse_hold_len = (int)sizeof mouse_hold;
            memcpy(mouse_hold, buf + i, (size_t)mouse_hold_len);
            return;
        }
        if (mlen > 0)
        {
            if (i > key0 && helper_keys)
                route_helper_keys(shell_keys, (char *)buf + key0, i - key0,
                        ed, edn);
            else if (i > key0)
                queue_editor(ed, edn, (char *)buf + key0, i - key0);
            route_mouse(btn, col, row, press, kind, (char *)buf + i, mlen,
                    ed, edn);
            i += mlen;
            key0 = i;
            continue;
        }
        /* Incomplete ESC that may become a mouse sequence. */
        if (buf[i] == 0x1b && i + 1 == len)
        {
            if (i > key0 && helper_keys)
                route_helper_keys(shell_keys, (char *)buf + key0, i - key0,
                        ed, edn);
            else if (i > key0)
                queue_editor(ed, edn, (char *)buf + key0, i - key0);
            mouse_hold[0] = 0x1b;
            mouse_hold_len = 1;
            return;
        }
        ++i;
    }
    if (len > key0 && helper_keys)
        route_helper_keys(shell_keys, (char *)buf + key0, len - key0, ed, edn);
    else if (len > key0)
        queue_editor(ed, edn, (char *)buf + key0, len - key0);
}

    static void
popup_redraw_editor(void)
{
#ifndef _WIN32
    if (editor_fd >= 0)
#else
    if (editor_fd != INVALID_SOCKET)
#endif
        comp_write(editor_fd, "REDRAW\n", 7);
}

    static void
handle_editor_line(char *line)
{
    if (strncmp(line, "HELLO editor ", 13) == 0)
        return;
    if (strcmp(line, "CURSOR hide") == 0)
    {
        cursor_hidden = 1;
        overlay_dirty = 1;
        return;
    }
    if (strcmp(line, "CURSOR show") == 0)
    {
        cursor_hidden = 0;
        overlay_dirty = 1;
        return;
    }
    if (strncmp(line, "KEYSHELL ", 9) == 0 || strncmp(line, "KEYAGENT ", 9) == 0)
    {
        int n = atoi(line + 9);

        if (n < 0)
            n = 0;
        if (n > COMP_BUF)
            n = COMP_BUF;
        ed_key_shell = line[3] == 'S';
        ed_key_need = n;
        ed_key_got = 0;
        return;
    }
    if (strncmp(line, "POPUPS ", 7) == 0)
    {
        char *p = line + 7;
        int n = 0;
        int i;
        int used = 0;

        popup_n = 0;
        if (sscanf(p, "%d%n", &n, &used) < 1)
            return;
        p += used;
        if (n < 0)
            n = 0;
        if (n > COMP_POPUPS)
            n = COMP_POPUPS;
        for (i = 0; i < n; ++i)
        {
            int r = 0, c = 0, h = 0, w = 0;

            used = 0;
            if (sscanf(p, " %d %d %d %d%n", &r, &c, &h, &w, &used) < 4
                    || used <= 0)
                break;
            p += used;
            if (h < 1 || w < 1 || popup_n >= COMP_POPUPS)
                continue;
            popup_rect[popup_n][0] = r;
            popup_rect[popup_n][1] = c;
            popup_rect[popup_n][2] = h;
            popup_rect[popup_n][3] = w;
            popup_n++;
        }
        overlay_dirty = 1;
        /* The shell may already have been painted over this frame.  Skipping
         * those cells now would leave the prompt there: the editor does not
         * draw them again.  A full redraw puts the popup back on top. */
        popup_redraw_editor();
        return;
    }
    if (strncmp(line, "LAYOUT ", 7) == 0)
    {
        int show = show_agent;

        sscanf(line + 7, "%d %d %d %d %d",
                &hole_row, &hole_col, &hole_h, &hole_w, &show_agent);
        overlay_on = show_agent && input_mode;
        send_agent_resize();
        overlay_dirty = 1;
        if (show != show_agent && editor_fd >= 0)
            comp_write(editor_fd, "REDRAW\n", 7);
        return;
    }
    if (strcmp(line, "MODE input") == 0
            || strncmp(line, "MODE input ", 11) == 0)
    {
        char ack[32];
        int seq = line[10] == ' ' ? atoi(line + 11) : 0;
        int n;

        input_mode = 1;
        overlay_on = show_agent;
        overlay_dirty = 1;
        if (editor_fd >= 0)
        {
            if (seq > 0)
                n = snprintf(ack, sizeof ack, "MODEOK %d\n", seq);
            else
                n = snprintf(ack, sizeof ack, "MODEOK\n");
            if (n > 0)
                comp_write(editor_fd, ack, (size_t)n);
        }
        return;
    }
    if (strcmp(line, "MODE standard") == 0)
    {
        input_mode = 0;
        overlay_on = 0;
        dump_agent_shadow();
        agent_shadow_due = 0;
        agent_shadow_ms = now_ms();
        return;
    }
    if (strncmp(line, "FOCUS ", 6) == 0)
    {
        focus_main = strcmp(line + 6, "main") == 0;
        focus_term = strcmp(line + 6, "term") == 0;
        /* The same cells are painted again, in color or in grey. */
        overlay_dirty = 1;
        return;
    }
    if (strncmp(line, "LAYOUTSHELL ", 12) == 0)
    {
        int show = show_shell;

        sscanf(line + 12, "%d %d %d %d %d",
                &shell_row, &shell_col, &shell_h, &shell_w, &show_shell);
        shell_overlay = show_shell && shell_input;
        send_shell_resize();
        overlay_dirty = 1;
        if (show != show_shell && editor_fd >= 0)
            comp_write(editor_fd, "REDRAW\n", 7);
        return;
    }
    if (strcmp(line, "MODESHELL input") == 0
            || strncmp(line, "MODESHELL input ", 16) == 0)
    {
        char ack[32];
        int seq = line[15] == ' ' ? atoi(line + 16) : 0;
        int n;

        shell_input = 1;
        shell_overlay = show_shell;
        overlay_dirty = 1;
        if (editor_fd >= 0)
        {
            if (seq > 0)
                n = snprintf(ack, sizeof ack, "SHELLMODEOK %d\n", seq);
            else
                n = snprintf(ack, sizeof ack, "SHELLMODEOK\n");
            if (n > 0)
                comp_write(editor_fd, ack, (size_t)n);
        }
        return;
    }
    if (strcmp(line, "MODESHELL standard") == 0)
    {
        shell_input = 0;
        shell_overlay = 0;
        dump_shell_shadow();
        shell_shadow_due = 0;
        shell_shadow_ms = now_ms();
        return;
    }
    if (strncmp(line, "STARTSHELL ", 11) == 0)
    {
        int rows = 0, cols = 0;

        if (sscanf(line + 11, "%d %d", &rows, &cols) != 2)
            return;
        spawn_shell(rows, cols);
        return;
    }
    if (strncmp(line, "START ", 6) == 0)
    {
        int rows = 0, cols = 0;
        char *cmd;

        if (sscanf(line + 6, "%d %d", &rows, &cols) != 2)
            return;
        cmd = strchr(line + 6, ' ');
        if (cmd != NULL)
            cmd = strchr(cmd + 1, ' ');
        spawn_agent(rows, cols, cmd != NULL ? cmd + 1 : "");
        return;
    }
    if (strcmp(line, "STOP") == 0 && agent_fd >= 0)
        comp_write(agent_fd, "STOP\n", 5);
    if (strcmp(line, "STOPSHELL") == 0 && shell_fd >= 0)
        comp_write(shell_fd, "STOP\n", 5);
}

    static void
handle_agent_line(char *line)
{
    if (strncmp(line, "HELLO agent ", 12) == 0)
    {
        send_agent_resize();
        return;
    }
    if (strncmp(line, "BEGINFRAME ", 11) == 0)
    {
        agent_building = 1;
        agent_build_nrows = 0;
        return;
    }
    if (strncmp(line, "ROW ", 4) == 0)
    {
        int r = atoi(line + 4);
        char *p = strchr(line + 4, ' ');

        if (r >= 0 && r < COMP_ROWS && p != NULL)
        {
            if (agent_building)
            {
                snprintf(agent_build[r], sizeof agent_build[r], "%s", p + 1);
                if (r + 1 > agent_build_nrows)
                    agent_build_nrows = r + 1;
            }
            else
            {
                snprintf(agent_rows[r], sizeof agent_rows[r], "%s", p + 1);
                if (r + 1 > agent_nrows)
                    agent_nrows = r + 1;
            }
        }
        return;
    }
    if (strcmp(line, "ENDFRAME") == 0)
    {
        if (agent_building)
        {
            int r;

            for (r = 0; r < agent_build_nrows; ++r)
                memcpy(agent_rows[r], agent_build[r], sizeof agent_rows[r]);
            agent_nrows = agent_build_nrows;
            agent_building = 0;
        }
        overlay_dirty = 1;
        if (!input_mode)
            agent_shadow_due = 1;
        return;
    }
    if (strncmp(line, "CURSOR ", 7) == 0)
    {
        int row = 0, col = 0, vis = 1;

        if (sscanf(line + 7, "%d %d %d", &row, &col, &vis) >= 2)
        {
            agent_cur_row = row;
            agent_cur_col = col;
            agent_cur_vis = vis;
            overlay_dirty = 1;
        }
        return;
    }
    if (strncmp(line, "TEXT ", 5) == 0)
    {
        int r = atoi(line + 5);
        char *p = strchr(line + 5, ' ');

        if (r >= 0 && r < COMP_ROWS && p != NULL)
            snprintf(agent_text[r], sizeof agent_text[r], "%s", p + 1);
        if (!input_mode)
            agent_shadow_due = 1;
        return;
    }
    if (strncmp(line, "EXIT ", 5) == 0 && editor_fd >= 0)
    {
        char msg[64];
        int n = snprintf(msg, sizeof msg, "AGENTEXIT %s\n", line + 5);

        comp_write(editor_fd, msg, (size_t)n);
        agent_pid = -1;
        overlay_on = 0;
    }
}

    static void
handle_shell_line(char *line)
{
    if (strncmp(line, "HELLO shell ", 12) == 0)
    {
        send_shell_resize();
        return;
    }
    if (strncmp(line, "BEGINFRAME ", 11) == 0)
    {
        shell_building = 1;
        shell_build_nrows = 0;
        return;
    }
    if (strncmp(line, "ROW ", 4) == 0)
    {
        int r = atoi(line + 4);
        char *p = strchr(line + 4, ' ');

        if (r >= 0 && r < COMP_ROWS && p != NULL)
        {
            if (shell_building)
            {
                snprintf(shell_build[r], sizeof shell_build[r], "%s", p + 1);
                if (r + 1 > shell_build_nrows)
                    shell_build_nrows = r + 1;
            }
            else
            {
                snprintf(shell_rows[r], sizeof shell_rows[r], "%s", p + 1);
                if (r + 1 > shell_nrows)
                    shell_nrows = r + 1;
            }
        }
        return;
    }
    if (strcmp(line, "ENDFRAME") == 0)
    {
        if (shell_building)
        {
            int r;

            for (r = 0; r < shell_build_nrows; ++r)
                memcpy(shell_rows[r], shell_build[r], sizeof shell_rows[r]);
            shell_nrows = shell_build_nrows;
            shell_building = 0;
        }
        overlay_dirty = 1;
        if (!shell_overlay)
            shell_shadow_due = 1;
        return;
    }
    if (strncmp(line, "CURSOR ", 7) == 0)
    {
        int row = 0, col = 0, vis = 1;

        if (sscanf(line + 7, "%d %d %d", &row, &col, &vis) >= 2)
        {
            shell_cur_row = row;
            shell_cur_col = col;
            shell_cur_vis = vis;
            overlay_dirty = 1;
        }
        return;
    }
    if (strncmp(line, "TEXT ", 5) == 0)
    {
        int r = atoi(line + 5);
        char *p = strchr(line + 5, ' ');

        if (r >= 0 && r < COMP_ROWS && p != NULL)
            snprintf(shell_text[r], sizeof shell_text[r], "%s", p + 1);
        if (!shell_overlay)
            shell_shadow_due = 1;
        return;
    }
    if (strncmp(line, "EXIT ", 5) == 0 && editor_fd >= 0)
    {
        char msg[64];
        int n = snprintf(msg, sizeof msg, "SHELLEXIT %s\n", line + 5);

        comp_write(editor_fd, msg, (size_t)n);
        shell_pid = -1;
        shell_overlay = 0;
        shell_input = 0;
        if (shell_fd >= 0)
        {
            close(shell_fd);
            shell_fd = -1;
            sh_line_len = 0;
        }
    }
}

#define CL_EDITOR 0
#define CL_AGENT  1
#define CL_SHELL  2

    static void
feed_client(int role, char *buf, int n)
{
    char *line;
    int *line_len;
    int i;

    if (role == CL_AGENT)
    {
        line = ag_line;
        line_len = &ag_line_len;
    }
    else if (role == CL_SHELL)
    {
        line = sh_line;
        line_len = &sh_line_len;
    }
    else
    {
        line = ed_line;
        line_len = &ed_line_len;
    }
    for (i = 0; i < n; ++i)
    {
        if (role == CL_EDITOR && ed_key_need > 0)
        {
            ed_key_buf[ed_key_got++] = buf[i];
            if (ed_key_got >= ed_key_need)
            {
                send_helper_keys(ed_key_shell, ed_key_buf, ed_key_got);
                ed_key_need = 0;
                ed_key_got = 0;
            }
            continue;
        }
        if (buf[i] == '\n')
        {
            line[*line_len] = '\0';
            if (role == CL_AGENT)
                handle_agent_line(line);
            else if (role == CL_SHELL)
                handle_shell_line(line);
            else
                handle_editor_line(line);
            *line_len = 0;
        }
        else if (*line_len + 1 < COMP_LINE)
            line[(*line_len)++] = buf[i];
    }
}

    static void
read_client(int *fdp, int role)
{
    char buf[4096];

    if (*fdp < 0)
        return;
    for (;;)
    {
        ssize_t n = read(*fdp, buf, sizeof buf);

        if (n < 0 && errno == EINTR)
            continue;
        if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK))
            return;
        if (n <= 0)
        {
            close(*fdp);
            *fdp = -1;
            return;
        }
        feed_client(role, buf, (int)n);
    }
}

    static int
hello_ok(char *line, const char *who)
{
    size_t n = strlen(who);

    if (strncmp(line, "HELLO ", 6) != 0)
        return 0;
    if (strncmp(line + 6, who, n) != 0 || line[6 + n] != ' ')
        return 0;
    return strcmp(line + 7 + n, comp_token) == 0;
}

    static void
drop_pending(int idx)
{
    int i;

    if (idx < 0 || idx >= pending_n)
        return;
    if (pending_fd[idx] >= 0)
        close(pending_fd[idx]);
    for (i = idx; i < pending_n - 1; ++i)
    {
        pending_fd[i] = pending_fd[i + 1];
        pend_len[i] = pend_len[i + 1];
        memcpy(pend_line[i], pend_line[i + 1], sizeof pend_line[i]);
    }
    pending_n--;
    if (pending_n >= 0 && pending_n < 4)
    {
        pending_fd[pending_n] = -1;
        pend_len[pending_n] = 0;
        pend_line[pending_n][0] = '\0';
    }
}

    static void
read_pending(int idx)
{
    char buf[256];
    ssize_t n;
    int i;
    int fd;
    int role = -1;

    if (idx < 0 || idx >= pending_n || pending_fd[idx] < 0)
        return;
    n = read(pending_fd[idx], buf, sizeof buf);
    if (n < 0 && (errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK))
        return;
    if (n <= 0)
    {
        drop_pending(idx);
        return;
    }
    for (i = 0; i < (int)n; ++i)
    {
        if (buf[i] != '\n')
        {
            if (pend_len[idx] + 1 < (int)sizeof pend_line[idx])
                pend_line[idx][pend_len[idx]++] = buf[i];
            continue;
        }
        pend_line[idx][pend_len[idx]] = '\0';
        fd = pending_fd[idx];
        pending_fd[idx] = -1;
        {
            char hello[128];

            snprintf(hello, sizeof hello, "%s", pend_line[idx]);
            if (hello_ok(hello, "editor") && editor_fd < 0)
            {
                editor_fd = fd;
                role = CL_EDITOR;
            }
            else if (hello_ok(hello, "agent") && agent_fd < 0)
            {
                agent_fd = fd;
                role = CL_AGENT;
            }
            else if (hello_ok(hello, "shell") && shell_fd < 0)
            {
                shell_fd = fd;
                role = CL_SHELL;
            }
            else
                close(fd);
            drop_pending(idx);
            if (role == CL_EDITOR)
                handle_editor_line(hello);
            else if (role == CL_AGENT)
                handle_agent_line(hello);
            else if (role == CL_SHELL)
                handle_shell_line(hello);
        }
        if (i + 1 < (int)n && role >= 0)
            feed_client(role, buf + i + 1, (int)n - i - 1);
        return;
    }
}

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

    static void
comp_unix(int argc, char **argv)
{
    struct termios orig, raw;
    int raw_on = 0;
    int slave = -1;
    int rows = 24, cols = 80;
    char **eargv;
    char inbuf[COMP_BUF];
    char outbuf[COMP_BUF];
    int in_len = 0, in_off = 0;
    int out_len = 0, out_off = 0;
    int in_eof = 0, master_eof = 0;
    int editor_out = 0;
    int status = 1;
    int wake_rd_wr[2];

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
        close(inner_master);
        if (listen_fd >= 0)
            close(listen_fd);
        if (wake_rd >= 0)
            close(wake_rd);
        if (wake_wr >= 0)
            close(wake_wr);
        signal(SIGWINCH, SIG_DFL);
        signal(SIGTERM, SIG_DFL);
        signal(SIGHUP, SIG_DFL);
        signal(SIGINT, SIG_DFL);
        signal(SIGQUIT, SIG_DFL);
        signal(SIGTSTP, SIG_DFL);
        signal(SIGCHLD, SIG_DFL);
        signal(SIGPIPE, SIG_DFL);
        execve(exe_path, eargv, environ);
        _exit(127);
    }
    close(slave);
    free(eargv);

    while (!got_term)
    {
        fd_set rf, wf;
        int maxfd = -1;
        int pr;

        if (got_winch)
        {
            got_winch = 0;
            read_size(&rows, &cols);
            screen_rows = rows;
            screen_cols = cols;
            apply_size(rows, cols);
        }
        if (wake_rd >= 0)
        {
            char drain[32];

            while (read(wake_rd, drain, sizeof drain) > 0)
                ;
        }
        if (got_chld || editor_pid > 0)
        {
            int st = 0;
            pid_t w;

            got_chld = 0;
            while ((w = waitpid(-1, &st, WNOHANG)) > 0)
            {
                if (w == editor_pid)
                {
                    if (WIFEXITED(st))
                        status = WEXITSTATUS(st);
                    else if (WIFSIGNALED(st))
                        status = 128 + WTERMSIG(st);
                    editor_pid = -1;
                }
                else if (w == agent_pid)
                    agent_pid = -1;
                else if (w == shell_pid)
                    shell_pid = -1;
            }
        }

        FD_ZERO(&rf);
        FD_ZERO(&wf);
        if (!in_eof && in_len == 0)
        {
            FD_SET(STDIN_FILENO, &rf);
            if (STDIN_FILENO > maxfd)
                maxfd = STDIN_FILENO;
        }
        if (in_len > in_off)
        {
            FD_SET(inner_master, &wf);
            if (inner_master > maxfd)
                maxfd = inner_master;
        }
        if (!master_eof && out_len == 0)
        {
            FD_SET(inner_master, &rf);
            if (inner_master > maxfd)
                maxfd = inner_master;
        }
        if (out_len > out_off || host_pend_len > host_pend_off)
        {
            FD_SET(STDOUT_FILENO, &wf);
            if (STDOUT_FILENO > maxfd)
                maxfd = STDOUT_FILENO;
        }
        if (wake_rd >= 0)
        {
            FD_SET(wake_rd, &rf);
            if (wake_rd > maxfd)
                maxfd = wake_rd;
        }
        if (listen_fd >= 0)
        {
            FD_SET(listen_fd, &rf);
            if (listen_fd > maxfd)
                maxfd = listen_fd;
        }
        if (editor_fd >= 0)
        {
            FD_SET(editor_fd, &rf);
            if (editor_fd > maxfd)
                maxfd = editor_fd;
        }
        if (agent_fd >= 0)
        {
            FD_SET(agent_fd, &rf);
            if (agent_fd > maxfd)
                maxfd = agent_fd;
        }
        if (shell_fd >= 0)
        {
            FD_SET(shell_fd, &rf);
            if (shell_fd > maxfd)
                maxfd = shell_fd;
        }
        {
            int pi;

            for (pi = 0; pi < pending_n; ++pi)
            {
                if (pending_fd[pi] < 0)
                    continue;
                FD_SET(pending_fd[pi], &rf);
                if (pending_fd[pi] > maxfd)
                    maxfd = pending_fd[pi];
            }
        }
        if (editor_pid < 0 && out_len == 0 && (master_eof || in_eof))
            break;
        {
            struct timeval tv;

            tv.tv_sec = 0;
            tv.tv_usec = (shell_esc_hold || mouse_hold_len > 0
                    || agent_shadow_due || shell_shadow_due
                    || host_pend_len > host_pend_off
                    || host_esc) ? 30000 : 200000;
            pr = select(maxfd + 1, &rf, &wf, NULL, &tv);
        }
        if (pr < 0)
        {
            if (errno == EINTR)
                continue;
            break;
        }
        if (pr == 0 && mouse_hold_len > 0)
        {
            int agent_keys = input_mode && focus_main && show_agent
                && agent_fd >= 0;
            int shell_keys = shell_input && focus_term && show_shell
                && shell_fd >= 0;

                if (mouse_hold_len == 1 && (unsigned char)mouse_hold[0] == 0x1b
                    && shell_keys)
            {
                mouse_hold_len = 0;
                shell_input = 0;
                shell_overlay = 0;
                dump_shell_shadow();
                if (editor_fd >= 0)
                    comp_write(editor_fd, "LEAVESHELL\n", 11);
            }
            else
            {
                char held[64];
                int hn = mouse_hold_len;

                memcpy(held, mouse_hold, (size_t)hn);
                mouse_hold_len = 0;
                if (agent_keys)
                    send_agent_keys(held, hn);
                else if (shell_keys)
                    send_shell_keys(held, hn);
                else if (in_len == 0)
                {
                    memcpy(inbuf, held, (size_t)hn);
                    in_len = hn;
                    in_off = 0;
                }
            }
        }
        else if (pr == 0 && shell_esc_hold && shell_input && focus_term
                && show_shell && shell_fd >= 0)
        {
            shell_esc_hold = 0;
            shell_input = 0;
            shell_overlay = 0;
            dump_shell_shadow();
            if (editor_fd >= 0)
                comp_write(editor_fd, "LEAVESHELL\n", 11);
        }
        if (listen_fd >= 0 && FD_ISSET(listen_fd, &rf))
        {
            int cfd = accept(listen_fd, NULL, NULL);

            if (cfd >= 0)
            {
                set_nonblock(cfd);
                if (pending_n < 4)
                {
                    pending_fd[pending_n] = cfd;
                    pend_len[pending_n] = 0;
                    pend_line[pending_n][0] = '\0';
                    pending_n++;
                }
                else
                    close(cfd);
            }
        }
        if (editor_fd >= 0 && FD_ISSET(editor_fd, &rf))
            read_client(&editor_fd, CL_EDITOR);
        if (agent_fd >= 0 && FD_ISSET(agent_fd, &rf))
            read_client(&agent_fd, CL_AGENT);
        if (shell_fd >= 0 && FD_ISSET(shell_fd, &rf))
            read_client(&shell_fd, CL_SHELL);
        {
            int pi = 0;

            while (pi < pending_n)
            {
                int before = pending_n;

                if (pending_fd[pi] >= 0 && FD_ISSET(pending_fd[pi], &rf))
                    read_pending(pi);
                if (pending_n == before)
                    pi++;
            }
        }
        flush_shadows();
        if (FD_ISSET(STDIN_FILENO, &rf) && in_len == 0)
        {
            ssize_t n = read(STDIN_FILENO, inbuf, sizeof inbuf);

            if (n < 0)
            {
                if (errno != EINTR && errno != EAGAIN && errno != EWOULDBLOCK)
                    in_eof = 1;
            }
            else if (n == 0)
                in_eof = 1;
            else
            {
                char edkeys[COMP_BUF];
                int edn = 0;

                route_stdin(inbuf, (int)n, edkeys, &edn);
                if (edn > 0)
                {
                    memcpy(inbuf, edkeys, (size_t)edn);
                    in_len = edn;
                    in_off = 0;
                }
            }
        }
        if (in_len > in_off && FD_ISSET(inner_master, &wf))
        {
            deliver_editor_intr(inbuf, &in_off, &in_len);
            if (in_len > in_off
                    && write_some(inner_master, inbuf, &in_off, &in_len) < 0)
                in_eof = 1;
        }
        if (FD_ISSET(inner_master, &rf) && out_len == 0)
        {
            ssize_t n = read(inner_master, outbuf, sizeof outbuf);

            if (n < 0)
            {
                if (errno != EINTR && errno != EAGAIN && errno != EWOULDBLOCK)
                    master_eof = 1;
            }
            else if (n == 0)
                master_eof = 1;
            else
            {
                out_len = (int)n;
                out_off = 0;
            }
        }
        /* Finish a queued overlay before later editor bytes, so an SGR
         * sequence is never split by the next editor frame. */
        if (host_pend_len > host_pend_off && FD_ISSET(STDOUT_FILENO, &wf))
        {
            int before_off = host_pend_off;
            int before_len = host_pend_len;

            if (write_some(STDOUT_FILENO, host_pend, &host_pend_off,
                        &host_pend_len) < 0)
                break;
            note_host_written(host_pend, before_off, before_len,
                    host_pend_off, host_pend_len);
        }
        if (out_len > out_off && host_pend_len == 0
                && FD_ISSET(STDOUT_FILENO, &wf))
        {
            int before_off = out_off;
            int before_len = out_len;

            if (write_some(STDOUT_FILENO, outbuf, &out_off, &out_len) < 0)
                break;
            note_host_written(outbuf, before_off, before_len, out_off, out_len);
            editor_out = 1;
        }
        /* A pty read can end inside an escape sequence.  Overlay only after
         * the editor stream is idle and that sequence is complete. */
        if (out_len == 0 && host_pend_len == 0 && editor_out && !master_eof)
        {
            for (;;)
            {
                ssize_t n = read(inner_master, outbuf, sizeof outbuf);
                int before_len;

                if (n <= 0)
                    break;
                out_len = (int)n;
                out_off = 0;
                before_len = out_len;
                if (write_some(STDOUT_FILENO, outbuf, &out_off, &out_len) < 0)
                    break;
                note_host_written(outbuf, 0, before_len, out_off, out_len);
                if (out_len > 0)
                    break;
            }
        }
        if (out_len == 0 && host_pend_len == 0 && host_esc == 0
                && (overlay_dirty || editor_out))
        {
            overlay_paint();
            overlay_dirty = 0;
            editor_out = 0;
            if (host_pend_len > host_pend_off)
            {
                int before_off = host_pend_off;
                int before_len = host_pend_len;

                (void)write_some(STDOUT_FILENO, host_pend, &host_pend_off,
                        &host_pend_len);
                note_host_written(host_pend, before_off, before_len,
                        host_pend_off, host_pend_len);
            }
        }
        if (editor_pid < 0 && out_len == 0)
        {
            /* Drain whatever the editor left, then leave with its status. */
            for (;;)
            {
                ssize_t n;

                if (host_pend_len > host_pend_off)
                {
                    if (write_some(STDOUT_FILENO, host_pend, &host_pend_off,
                                &host_pend_len) < 0)
                        break;
                    if (host_pend_len > host_pend_off)
                        break;
                }
                if (out_len > out_off)
                {
                    if (write_some(STDOUT_FILENO, outbuf, &out_off, &out_len) < 0)
                        break;
                    if (out_len > out_off)
                        break;
                }
                n = read(inner_master, outbuf, sizeof outbuf);
                if (n > 0)
                {
                    out_len = (int)n;
                    out_off = 0;
                    continue;
                }
                break;
            }
            if (out_len == 0)
                break;
        }
        if (editor_pid < 0 && out_len == 0 && host_pend_len > host_pend_off)
        {
            if (write_some(STDOUT_FILENO, host_pend, &host_pend_off,
                        &host_pend_len) < 0)
                break;
        }
    }

    if (host_pend_len > host_pend_off)
        host_write(host_pend + host_pend_off,
                (size_t)(host_pend_len - host_pend_off));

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
    if (agent_pid > 1)
        kill(agent_pid, SIGTERM);
    if (shell_pid > 1)
        kill(shell_pid, SIGTERM);
    if (inner_master >= 0)
        close(inner_master);
    if (raw_on)
        tcsetattr(STDIN_FILENO, TCSANOW, &orig);
    exit(status);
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

#define COMP_ROWS 256
#define COMP_LINE 32768

static HANDLE host_out = NULL;
static HANDLE host_in = NULL;
static HANDLE ed_in = NULL;
static HANDLE ed_out = NULL;
static HPCON ed_hpc = NULL;
static HANDLE editor_proc = NULL;
static HANDLE agent_proc = NULL;
static HANDLE shell_proc = NULL;
static SOCKET listen_fd = INVALID_SOCKET;
static SOCKET editor_fd = INVALID_SOCKET;
static SOCKET agent_fd = INVALID_SOCKET;
static SOCKET shell_fd = INVALID_SOCKET;
static SOCKET pending_fd[4] = {
    INVALID_SOCKET, INVALID_SOCKET, INVALID_SOCKET, INVALID_SOCKET
};
static int pending_n = 0;
static int shell_esc_hold = 0;
static char comp_token[32];
static int hole_row = 1, hole_col = 1, hole_h = 0, hole_w = 0;
static int show_agent = 0;
static int input_mode = 0;
static int focus_main = 1;
static int overlay_on = 0;
static int overlay_dirty = 0;
static int shell_row = 1, shell_col = 1, shell_h = 0, shell_w = 0;
static int show_shell = 0;
static int shell_input = 0;
static int focus_term = 0;
static int shell_overlay = 0;
static int cursor_hidden = 0;
#define COMP_POPUPS 32
static int popup_n = 0;
static int popup_rect[COMP_POPUPS][4];
static int screen_rows = 24;
static int screen_cols = 80;
static char agent_rows[COMP_ROWS][COMP_LINE];
static int agent_nrows = 0;
static char agent_build[COMP_ROWS][COMP_LINE];
static int agent_build_nrows = 0;
static int agent_building = 0;
static char agent_text[COMP_ROWS][4096];
static int agent_cur_row = 0;
static int agent_cur_col = 0;
static int agent_cur_vis = 1;
static int agent_shadow_due = 0;
static DWORD agent_shadow_ms = 0;
static char shell_rows[COMP_ROWS][COMP_LINE];
static int shell_nrows = 0;
static char shell_build[COMP_ROWS][COMP_LINE];
static int shell_build_nrows = 0;
static int shell_building = 0;
static char shell_text[COMP_ROWS][4096];
static int shell_cur_row = 0;
static int shell_cur_col = 0;
static int shell_cur_vis = 1;
static int shell_shadow_due = 0;
static DWORD shell_shadow_ms = 0;
static char ed_line[COMP_LINE];
static int ed_line_len = 0;
static char ed_key_buf[COMP_BUF];
static int ed_key_need = 0;
static int ed_key_got = 0;
static int ed_key_shell = 0;
static char ag_line[COMP_LINE];
static int ag_line_len = 0;
static char sh_line[COMP_LINE];
static int sh_line_len = 0;
static char pend_line[4][128];
static int pend_len[4];
static char mouse_hold[64];
static int mouse_hold_len = 0;
static int host_esc = 0;

    static void
host_esc_feed(const char *s, int n)
{
    int i;

    for (i = 0; i < n; ++i)
    {
        unsigned char c = (unsigned char)s[i];

        switch (host_esc)
        {
        case 0:
            if (c == 0x1b)
                host_esc = 1;
            break;
        case 1:
            if (c == '[')
                host_esc = 2;
            else if (c == ']')
                host_esc = 3;
            else if (c == 'P' || c == 'X' || c == '^' || c == '_')
                host_esc = 5;
            else if (c == '(' || c == ')' || c == '*' || c == '+')
                host_esc = 7;
            else
                host_esc = 0;
            break;
        case 2:
            if (c >= 0x40 && c <= 0x7e)
                host_esc = 0;
            break;
        case 3:
            if (c == 0x07)
                host_esc = 0;
            else if (c == 0x1b)
                host_esc = 4;
            break;
        case 4:
            host_esc = (c == '\\') ? 0 : 3;
            break;
        case 5:
            if (c == 0x07)
                host_esc = 0;
            else if (c == 0x1b)
                host_esc = 6;
            break;
        case 6:
            host_esc = (c == '\\') ? 0 : 5;
            break;
        default:
            host_esc = 0;
            break;
        }
    }
}

    static void
host_write(const char *buf, size_t len)
{
    DWORD off = 0;

    if (host_out == NULL || len == 0)
        return;
    while (off < (DWORD)len)
    {
        DWORD wrote = 0;

        if (!WriteFile(host_out, buf + off, (DWORD)len - off, &wrote, NULL)
                || wrote == 0)
        {
            if (off > 0)
                host_esc_feed(buf, (int)off);
            return;
        }
        off += wrote;
    }
    host_esc_feed(buf, (int)len);
}

    static void
comp_write(SOCKET fd, const char *buf, size_t len)
{
    size_t off = 0;

    if (fd == INVALID_SOCKET || len == 0)
        return;
    while (off < len)
    {
        int n = send(fd, buf + off, (int)(len - off), 0);

        if (n == SOCKET_ERROR)
        {
            int err = WSAGetLastError();

            if (err == WSAEWOULDBLOCK)
            {
                fd_set wf;
                struct timeval tv;

                FD_ZERO(&wf);
                FD_SET(fd, &wf);
                tv.tv_sec = 0;
                tv.tv_usec = 50000;
                (void)select(0, NULL, &wf, NULL, &tv);
                continue;
            }
            return;
        }
        if (n == 0)
            return;
        off += (size_t)n;
    }
}

    static void
sock_nonblock(SOCKET fd)
{
    u_long nb = 1;

    ioctlsocket(fd, FIONBIO, &nb);
}

    static int
start_listen(void)
{
    struct sockaddr_in addr;
    int alen = sizeof addr;
    SOCKET fd;
    int port;
    WSADATA wsa;
    char portbuf[16];

    if (WSAStartup(MAKEWORD(2, 2), &wsa) != 0)
        return -1;
    fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd == INVALID_SOCKET)
        return -1;
    memset(&addr, 0, sizeof addr);
    addr.sin_family = AF_INET;
    addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    addr.sin_port = 0;
    if (bind(fd, (struct sockaddr *)&addr, sizeof addr) != 0
            || listen(fd, 4) != 0
            || getsockname(fd, (struct sockaddr *)&addr, &alen) != 0)
    {
        closesocket(fd);
        return -1;
    }
    port = ntohs(addr.sin_port);
    snprintf(comp_token, sizeof comp_token, "%lu%lu",
            (unsigned long)GetCurrentProcessId(),
            (unsigned long)GetTickCount());
    snprintf(portbuf, sizeof portbuf, "%d", port);
    SetEnvironmentVariableA("AVIM_COMP_PORT", portbuf);
    SetEnvironmentVariableA("AVIM_COMP_TOKEN", comp_token);
    sock_nonblock(fd);
    listen_fd = fd;
    return port;
}

#define PAINT_BUF (256 * 1024)
static char paint_buf[PAINT_BUF];
static size_t paint_len = 0;

    static void
paint_flush(void)
{
    if (paint_len > 0)
    {
        host_write(paint_buf, paint_len);
        paint_len = 0;
    }
}

    static void
paint_add(const char *s, size_t n)
{
    while (n > 0)
    {
        size_t room = PAINT_BUF - paint_len;
        size_t chunk = n < room ? n : room;

        memcpy(paint_buf + paint_len, s, chunk);
        paint_len += chunk;
        s += chunk;
        n -= chunk;
        if (paint_len == PAINT_BUF)
            paint_flush();
    }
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

    /* The helper sends 24-bit SGR.  Grey the foreground.  The background
     * stays, so an unfocused panel is the same color as the others. */
    static size_t
dim_color_sgr(const char *in, size_t inlen, char *out, size_t outlen)
{
    unsigned fr, fg, fb, br, bg, bb;
    const char *p;
    int fy, n;

    p = strstr(in, "38;2;");
    if (p != NULL && sscanf(p, "38;2;%u;%u;%u;48;2;%u;%u;%u",
                &fr, &fg, &fb, &br, &bg, &bb) == 6)
    {
        fy = 0x6c;
        n = snprintf(out, outlen, "%.*s38;2;%d;%d;%d;48;2;%u;%u;%um",
                (int)(p - in), in, fy, fy, fy, br, bg, bb);
        if (n > 0 && (size_t)n < outlen)
            return (size_t)n;
    }
    if (inlen >= outlen)
        return 0;
    memcpy(out, in, inlen);
    out[inlen] = '\0';
    return inlen;
}

    /* Paint one helper row, skipping cells a popup covers.  Each visible run
     * starts with a cursor move so the dialog drawn by the editor stays put.
     * "dim" greys the row: the panel does not have the cursor. */
    static void
overlay_row(int screen_row, int screen_col, const char *s, int maxcells,
        int dim)
{
    char seq[64];
    char sgr[96];
    char last[96];
    size_t sgr_len = 0;
    size_t last_len = 0;
    int cells = 0;
    int run = 0;

    last[0] = '\0';
    while (*s != '\0' && cells < maxcells)
    {
        if (s[0] == '\033' && s[1] == '[')
        {
            const char *p = s + 2;
            size_t n;

            while (*p != '\0' && (*p < '@' || *p > '~'))
                ++p;
            if (*p != '\0')
                ++p;
            n = (size_t)(p - s);
            if (n >= sizeof sgr)
                n = sizeof sgr - 1;
            memcpy(sgr, s, n);
            sgr[n] = '\0';
            if (dim)
            {
                char greyed[128];
                size_t gn = dim_color_sgr(sgr, n, greyed, sizeof greyed);

                if (gn > 0 && gn < sizeof sgr)
                {
                    memcpy(sgr, greyed, gn);
                    sgr[gn] = '\0';
                    n = gn;
                }
            }
            sgr_len = n;
            memcpy(last, sgr, n + 1);
            last_len = n;
            s = p;
            continue;
        }
        {
            unsigned char c = (unsigned char)*s;
            int n = 1;
            int i;
            int covered;

            if ((c & 0xe0) == 0xc0)
                n = 2;
            else if ((c & 0xf0) == 0xe0)
                n = 3;
            else if ((c & 0xf8) == 0xf0)
                n = 4;
            for (i = 1; i < n; ++i)
            {
                if (s[i] == '\0')
                {
                    n = i;
                    break;
                }
            }
            covered = cell_covered(screen_row, screen_col + cells);
            if (!covered)
            {
                if (!run)
                {
                    int cn = snprintf(seq, sizeof seq, "\033[%d;%dH",
                            screen_row, screen_col + cells);

                    if (cn > 0)
                        paint_add(seq, (size_t)cn);
                    run = 1;
                    if (sgr_len == 0 && last_len > 0)
                        paint_add(last, last_len);
                }
                if (sgr_len > 0)
                {
                    paint_add(sgr, sgr_len);
                    sgr_len = 0;
                }
                paint_add(s, (size_t)n);
            }
            else
            {
                run = 0;
                sgr_len = 0;
            }
            s += n;
            ++cells;
        }
    }
    while (cells < maxcells)
    {
        if (!cell_covered(screen_row, screen_col + cells))
        {
            if (!run)
            {
                int cn = snprintf(seq, sizeof seq, "\033[%d;%dH",
                        screen_row, screen_col + cells);

                if (cn > 0)
                    paint_add(seq, (size_t)cn);
                run = 1;
                if (last_len > 0)
                    paint_add(last, last_len);
            }
            paint_add(" ", 1);
        }
        else
            run = 0;
        ++cells;
    }
}

    static void
overlay_rect(int row, int col, int h, int w, char rows[][COMP_LINE], int nrows,
        int dim)
{
    int r;
    int maxw;

    if (h < 1 || w < 1)
        return;
    maxw = w;
    if (col + maxw - 1 > screen_cols)
        maxw = screen_cols - col + 1;
    if (maxw < 1)
        return;
    for (r = 0; r < h; ++r)
    {
        if (row + r > screen_rows)
            break;
        if (r < nrows)
            overlay_row(row + r, col, rows[r], maxw, dim);
        else
            overlay_row(row + r, col, "", maxw, dim);
    }
}

    static int
place_helper_cursor(void);

    static void
overlay_paint(void)
{
    int painted = 0;

    if (overlay_on && show_agent && hole_h > 0 && hole_w > 0)
    {
        if (!painted)
        {
            /* Hide before the first cursor move.  A terminal that ignores
             * synchronized updates would otherwise flash the cursor on every
             * row of the panel, and again on the saved editor cursor. */
            paint_add("\033[?25l", 6);
            paint_add("\033[?2026h", 8);
            paint_add("\0337", 2);
        }
        overlay_rect(hole_row, hole_col, hole_h, hole_w, agent_rows, agent_nrows,
                !focus_main);
        painted = 1;
    }
    if (shell_overlay && show_shell && shell_h > 0 && shell_w > 0)
    {
        if (!painted)
        {
            /* Hide before the first cursor move.  A terminal that ignores
             * synchronized updates would otherwise flash the cursor on every
             * row of the panel, and again on the saved editor cursor. */
            paint_add("\033[?25l", 6);
            paint_add("\033[?2026h", 8);
            paint_add("\0337", 2);
        }
        overlay_rect(shell_row, shell_col, shell_h, shell_w, shell_rows,
                shell_nrows, !focus_term);
        painted = 1;
    }
    if (painted)
    {
        paint_add("\033[0m\0338", 6);
        /* Standard Mode keeps the host cursor hidden.  The unfocused shell
         * still paints here, and showing the cursor after that paint would
         * undo the hide. */
        if (cursor_hidden)
            paint_add("\033[?25l", 6);
        else if (!place_helper_cursor() && popup_n == 0)
            paint_add("\033[?25h", 6);
        paint_add("\033[?2026l", 8);
        paint_flush();
    }
    else if (cursor_hidden)
    {
        /* The editor frame may have shown the cursor.  Hide it again after
         * that frame, including when no helper overlay is painted. */
        paint_add("\033[?25l", 6);
        paint_flush();
    }
}

    static int
place_helper_cursor(void)
{
    char seq[48];
    int row;
    int col;
    int vis;
    int n;

    if (cursor_hidden)
        return 0;
    if (overlay_on && show_agent && focus_main && hole_h > 0 && hole_w > 0)
    {
        row = hole_row + agent_cur_row;
        col = hole_col + agent_cur_col;
        vis = agent_cur_vis;
    }
    else if (shell_overlay && show_shell && focus_term
            && shell_h > 0 && shell_w > 0)
    {
        row = shell_row + shell_cur_row;
        col = shell_col + shell_cur_col;
        vis = shell_cur_vis;
    }
    else
        return 0;

    if (row < 1)
        row = 1;
    if (col < 1)
        col = 1;
    if (row > screen_rows)
        row = screen_rows;
    if (col > screen_cols)
        col = screen_cols;
    if (cell_covered(row, col))
        return 0;
    n = snprintf(seq, sizeof seq, "\033[%d;%dH", row, col);
    if (n > 0)
        paint_add(seq, (size_t)n);
    if (vis)
        paint_add("\033[?25h", 6);
    else
        paint_add("\033[?25l", 6);
    return 1;
}

    static void
send_agent_keys(char *buf, int len)
{
    char hdr[32];
    int n;

    if (agent_fd == INVALID_SOCKET || len <= 0)
        return;
    n = snprintf(hdr, sizeof hdr, "KEY %d\n", len);
    comp_write(agent_fd, hdr, (size_t)n);
    comp_write(agent_fd, buf, (size_t)len);
}

    static void
send_shell_keys(char *buf, int len)
{
    char hdr[32];
    int n;

    if (shell_fd == INVALID_SOCKET || len <= 0)
        return;
    n = snprintf(hdr, sizeof hdr, "KEY %d\n", len);
    comp_write(shell_fd, hdr, (size_t)n);
    comp_write(shell_fd, buf, (size_t)len);
}

    static void
dump_agent_shadow(void)
{
    int r;
    char msg[4200];
    static char colors[COMP_LINE];
    static char hlmsg[COMP_LINE + 32];
    int n;

    if (editor_fd == INVALID_SOCKET)
        return;
    comp_write(editor_fd, "BEGINSHADOW\n", 12);
    for (r = 0; r < agent_nrows; ++r)
    {
        n = snprintf(msg, sizeof msg, "SHADOW %d %s\n", r, agent_text[r]);
        comp_write(editor_fd, msg, (size_t)n);
        shadow_colors(agent_rows[r], colors, sizeof colors);
        n = snprintf(hlmsg, sizeof hlmsg, "SHADOWHL %d %s\n", r, colors);
        comp_write(editor_fd, hlmsg, (size_t)n);
    }
    comp_write(editor_fd, "ENDSHADOW\n", 10);
}

    static void
dump_shell_shadow(void)
{
    int r;
    char msg[4200];
    static char colors[COMP_LINE];
    static char hlmsg[COMP_LINE + 32];
    int n;

    if (editor_fd == INVALID_SOCKET)
        return;
    comp_write(editor_fd, "BEGINSHELL\n", 11);
    for (r = 0; r < shell_nrows; ++r)
    {
        n = snprintf(msg, sizeof msg, "SHELLTEXT %d %s\n", r, shell_text[r]);
        comp_write(editor_fd, msg, (size_t)n);
        shadow_colors(shell_rows[r], colors, sizeof colors);
        n = snprintf(hlmsg, sizeof hlmsg, "SHELLHL %d %s\n", r, colors);
        comp_write(editor_fd, hlmsg, (size_t)n);
    }
    comp_write(editor_fd, "ENDSHELL\n", 9);
}

    static void
flush_shadows(void)
{
    DWORD now = GetTickCount();

    if (agent_shadow_due && !input_mode && now - agent_shadow_ms >= 30)
    {
        dump_agent_shadow();
        agent_shadow_due = 0;
        agent_shadow_ms = now;
    }
    if (shell_shadow_due && !shell_overlay && now - shell_shadow_ms >= 30)
    {
        dump_shell_shadow();
        shell_shadow_due = 0;
        shell_shadow_ms = now;
    }
}

    static void
send_agent_resize(void)
{
    char msg[64];
    int n;

    if (agent_fd == INVALID_SOCKET || hole_h < 1 || hole_w < 1)
        return;
    n = snprintf(msg, sizeof msg, "RESIZE %d %d\n", hole_h, hole_w);
    comp_write(agent_fd, msg, (size_t)n);
}

    static void
send_shell_resize(void)
{
    char msg[64];
    int n;

    if (shell_fd == INVALID_SOCKET || shell_h < 1 || shell_w < 1)
        return;
    n = snprintf(msg, sizeof msg, "RESIZE %d %d\n", shell_h, shell_w);
    comp_write(shell_fd, msg, (size_t)n);
}

    static int
spawn_helper(int shell, int rows, int cols, const char *cmd)
{
    char rowsbuf[16], colsbuf[16];
    char cmdline[COMP_PATH + 32];
    STARTUPINFOA si;
    PROCESS_INFORMATION pi;

    snprintf(rowsbuf, sizeof rowsbuf, "%d", rows > 0 ? rows : (shell ? 6 : 24));
    snprintf(colsbuf, sizeof colsbuf, "%d", cols > 0 ? cols : 80);
    SetEnvironmentVariableA("AVIM_AGENT_ROWS", rowsbuf);
    SetEnvironmentVariableA("AVIM_AGENT_COLS", colsbuf);
    SetEnvironmentVariableA("AVIM_AGENT_CMD", cmd != NULL ? cmd : "");
    if (shell)
        SetEnvironmentVariableA("AVIM_HELPER_ROLE", "shell");
    else
        SetEnvironmentVariableA("AVIM_HELPER_ROLE", NULL);
    snprintf(cmdline, sizeof cmdline, "\"%s\" --avim-agent", exe_path);
    memset(&si, 0, sizeof si);
    si.cb = sizeof si;
    memset(&pi, 0, sizeof pi);
    if (!CreateProcessA(exe_path, cmdline, NULL, NULL, FALSE,
                CREATE_NO_WINDOW, NULL, NULL, &si, &pi))
        return -1;
    CloseHandle(pi.hThread);
    if (shell)
        shell_proc = pi.hProcess;
    else
        agent_proc = pi.hProcess;
    SetEnvironmentVariableA("AVIM_HELPER_ROLE", NULL);
    return 0;
}

    static void
spawn_agent(int rows, int cols, const char *cmd)
{
    if (agent_proc != NULL)
        return;
    if (hole_h > 0)
        rows = hole_h;
    if (hole_w > 0)
        cols = hole_w;
    spawn_helper(0, rows, cols, cmd);
}

    static void
spawn_shell(int rows, int cols)
{
    if (shell_proc != NULL)
        return;
    if (shell_h > 0)
        rows = shell_h;
    if (shell_w > 0)
        cols = shell_w;
    spawn_helper(1, rows, cols, "");
}

    static int
in_hole(int row, int col, int hr, int hc, int hh, int hw)
{
    return hh > 0 && hw > 0
        && row >= hr && row < hr + hh
        && col >= hc && col < hc + hw;
}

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

    static int
encode_mouse(char *out, int outlen, int kind, int btn, int col, int row,
        int press)
{
    if (kind == 1)
        return snprintf(out, (size_t)outlen, "\033[<%d;%d;%d%c",
                btn, col, row, press ? 'M' : 'm');
    if (kind == 2)
    {
        if (outlen < 6)
            return 0;
        out[0] = 0x1b;
        out[1] = '[';
        out[2] = 'M';
        out[3] = (char)btn;
        out[4] = (char)(col + 32);
        out[5] = (char)(row + 32);
        return 6;
    }
    return snprintf(out, (size_t)outlen, "\033[%d;%d;%dM", btn, col, row);
}

    static void
queue_editor(char *dst, int *dn, char *src, int n)
{
    if (n <= 0)
        return;
    if (*dn + n > COMP_BUF)
        n = COMP_BUF - *dn;
    if (n <= 0)
        return;
    memcpy(dst + *dn, src, (size_t)n);
    *dn += n;
}

    static void
route_mouse(int btn, int col, int row, int press, int kind,
        const char *raw, int rawlen, char *ed, int *edn)
{
    char seq[64];
    int n;
    int prow, pcol;

    if (overlay_on && show_agent && agent_fd != INVALID_SOCKET
            && in_hole(row, col, hole_row, hole_col, hole_h, hole_w))
    {
        prow = row - hole_row + 1;
        pcol = col - hole_col + 1;
        n = encode_mouse(seq, (int)sizeof seq, kind, btn, pcol, prow, press);
        if (n > 0)
            send_agent_keys(seq, n);
        return;
    }
    if (shell_overlay && show_shell && shell_fd != INVALID_SOCKET
            && in_hole(row, col, shell_row, shell_col, shell_h, shell_w))
    {
        prow = row - shell_row + 1;
        pcol = col - shell_col + 1;
        n = encode_mouse(seq, (int)sizeof seq, kind, btn, pcol, prow, press);
        if (n > 0)
            send_shell_keys(seq, n);
        return;
    }
    queue_editor(ed, edn, (char *)raw, rawlen);
}

    static char leave_hold[64];
    static int leave_hold_len = 0;

    /* CTRL-] leaves Input Mode.  See the Unix copy of leave_key_len(). */
    static int
leave_key_len(const unsigned char *s, int n)
    {
        int i;

        if (n <= 0)
            return 0;
        if (s[0] == 0x1d)
            return 1;
        if (s[0] != 0x1b)
            return 0;
        if (n < 2)
            return -1;
        if (s[1] != '[')
            return 0;
        for (i = 2; i < n; ++i)
        {
            unsigned char c = s[i];

            if (c < 0x40 || c > 0x7e)
                continue;
            {
                int body = i - 2;

                if (c == 'u' && body >= 4
                        && (memcmp(s + 2, "93;5", 4) == 0
                            || memcmp(s + 2, "29;5", 4) == 0
                            || memcmp(s + 2, "27;2", 4) == 0
                            || memcmp(s + 2, "27;5", 4) == 0))
                {
                    char next = (body == 4) ? (char)c : (char)s[6];

                    if (body == 4 || next == ';' || next == ':')
                        return i + 1;
                }
                if (c == '~' && body == 7
                        && (memcmp(s + 2, "27;5;29", 7) == 0
                            || memcmp(s + 2, "27;5;93", 7) == 0
                            || memcmp(s + 2, "27;2;27", 7) == 0
                            || memcmp(s + 2, "27;5;27", 7) == 0))
                    return i + 1;
            }
            return 0;
        }
        return -1;
    }

    static void
send_routed(int shell, char *buf, int len)
    {
        if (shell)
            send_shell_keys(buf, len);
        else
            send_agent_keys(buf, len);
    }

    static void
leave_helper(int shell)
    {
        if (shell)
        {
            shell_input = 0;
            shell_overlay = 0;
            overlay_dirty = 1;
            dump_shell_shadow();
            if (editor_fd != INVALID_SOCKET)
                comp_write(editor_fd, "LEAVESHELL\n", 11);
        }
        else
        {
            input_mode = 0;
            overlay_on = 0;
            overlay_dirty = 1;
            dump_agent_shadow();
            if (editor_fd != INVALID_SOCKET)
                comp_write(editor_fd, "LEAVE\n", 6);
        }
    }

    static void
route_helper_keys(int shell, char *keys, int kn, char *ed, int *edn)
    {
        unsigned char buf[COMP_BUF + 64];
        int n = 0;
        int i = 0;
        int start = 0;

        if (leave_hold_len > 0)
        {
            memcpy(buf, leave_hold, (size_t)leave_hold_len);
            n = leave_hold_len;
            leave_hold_len = 0;
        }
        if (kn > 0 && n < (int)sizeof buf)
        {
            if (n + kn > (int)sizeof buf)
                kn = (int)sizeof buf - n;
            memcpy(buf + n, keys, (size_t)kn);
            n += kn;
        }
        while (i < n)
        {
            int L = leave_key_len(buf + i, n - i);

            if (L < 0 && n - i == 1 && buf[i] == 0x1b)
            {
                if (shell)
                {
                    if (i > start)
                        send_routed(shell, (char *)buf + start, i - start);
                    shell_esc_hold = 1;
                    return;
                }
                L = 0;
            }
            if (L < 0)
            {
                if (i > start)
                    send_routed(shell, (char *)buf + start, i - start);
                leave_hold_len = n - i;
                if (leave_hold_len > (int)sizeof leave_hold)
                    leave_hold_len = (int)sizeof leave_hold;
                memcpy(leave_hold, buf + i, (size_t)leave_hold_len);
                return;
            }
            if (L > 0)
            {
                if (i > start)
                    send_routed(shell, (char *)buf + start, i - start);
                leave_helper(shell);
                i += L;
                start = i;
                continue;
            }
            ++i;
        }
        if (shell)
        {
            if (shell_input && n > start)
                send_shell_keys((char *)buf + start, n - start);
            else if (!shell_input && n > start)
                queue_editor(ed, edn, (char *)buf + start, n - start);
        }
        else
        {
            if (input_mode && n > start)
                send_agent_keys((char *)buf + start, n - start);
            else if (!input_mode && n > start)
                queue_editor(ed, edn, (char *)buf + start, n - start);
        }
    }

    static void
route_stdin(char *inbuf, int n, char *ed, int *edn)
{
    unsigned char buf[COMP_BUF + 64];
    int len = 0;
    int i = 0;
    int key0 = 0;
    int agent_keys = input_mode && focus_main && show_agent
        && agent_fd != INVALID_SOCKET;
    int shell_keys = shell_input && focus_term && show_shell
        && shell_fd != INVALID_SOCKET;
    int helper_keys = agent_keys || shell_keys;

    *edn = 0;
    if (mouse_hold_len > 0)
    {
        memcpy(buf, mouse_hold, (size_t)mouse_hold_len);
        len = mouse_hold_len;
        mouse_hold_len = 0;
    }
    if (shell_esc_hold && helper_keys && shell_keys)
    {
        buf[len++] = 0x1b;
        shell_esc_hold = 0;
    }
    if (n > 0)
    {
        memcpy(buf + len, inbuf, (size_t)n);
        len += n;
    }
    if (!helper_keys && !(overlay_on || shell_overlay))
    {
        queue_editor(ed, edn, (char *)buf, len);
        return;
    }
    while (i < len)
    {
        int btn = 0, col = 0, row = 0, press = 0, kind = 0;
        int mlen = mouse_seq(buf + i, len - i, &btn, &col, &row, &press, &kind);

        if (mlen < 0)
        {
            if (i > key0 && helper_keys)
                route_helper_keys(shell_keys, (char *)buf + key0, i - key0,
                        ed, edn);
            else if (i > key0)
                queue_editor(ed, edn, (char *)buf + key0, i - key0);
            mouse_hold_len = len - i;
            if (mouse_hold_len > (int)sizeof mouse_hold)
                mouse_hold_len = (int)sizeof mouse_hold;
            memcpy(mouse_hold, buf + i, (size_t)mouse_hold_len);
            return;
        }
        if (mlen > 0)
        {
            if (i > key0 && helper_keys)
                route_helper_keys(shell_keys, (char *)buf + key0, i - key0,
                        ed, edn);
            else if (i > key0)
                queue_editor(ed, edn, (char *)buf + key0, i - key0);
            route_mouse(btn, col, row, press, kind, (char *)buf + i, mlen,
                    ed, edn);
            i += mlen;
            key0 = i;
            continue;
        }
        if (buf[i] == 0x1b && i + 1 == len)
        {
            if (i > key0 && helper_keys)
                route_helper_keys(shell_keys, (char *)buf + key0, i - key0,
                        ed, edn);
            else if (i > key0)
                queue_editor(ed, edn, (char *)buf + key0, i - key0);
            mouse_hold[0] = 0x1b;
            mouse_hold_len = 1;
            return;
        }
        ++i;
    }
    if (len > key0 && helper_keys)
        route_helper_keys(shell_keys, (char *)buf + key0, len - key0, ed, edn);
    else if (len > key0)
        queue_editor(ed, edn, (char *)buf + key0, len - key0);
}

    static void
popup_redraw_editor(void)
{
#ifndef _WIN32
    if (editor_fd >= 0)
#else
    if (editor_fd != INVALID_SOCKET)
#endif
        comp_write(editor_fd, "REDRAW\n", 7);
}

    static void
handle_editor_line(char *line)
{
    if (strncmp(line, "HELLO editor ", 13) == 0)
        return;
    if (strcmp(line, "CURSOR hide") == 0)
    {
        cursor_hidden = 1;
        overlay_dirty = 1;
        return;
    }
    if (strcmp(line, "CURSOR show") == 0)
    {
        cursor_hidden = 0;
        overlay_dirty = 1;
        return;
    }
    if (strncmp(line, "KEYSHELL ", 9) == 0 || strncmp(line, "KEYAGENT ", 9) == 0)
    {
        int n = atoi(line + 9);

        if (n < 0)
            n = 0;
        if (n > COMP_BUF)
            n = COMP_BUF;
        ed_key_shell = line[3] == 'S';
        ed_key_need = n;
        ed_key_got = 0;
        return;
    }
    if (strncmp(line, "POPUPS ", 7) == 0)
    {
        char *p = line + 7;
        int n = 0;
        int i;
        int used = 0;

        popup_n = 0;
        if (sscanf(p, "%d%n", &n, &used) < 1)
            return;
        p += used;
        if (n < 0)
            n = 0;
        if (n > COMP_POPUPS)
            n = COMP_POPUPS;
        for (i = 0; i < n; ++i)
        {
            int r = 0, c = 0, h = 0, w = 0;

            used = 0;
            if (sscanf(p, " %d %d %d %d%n", &r, &c, &h, &w, &used) < 4
                    || used <= 0)
                break;
            p += used;
            if (h < 1 || w < 1 || popup_n >= COMP_POPUPS)
                continue;
            popup_rect[popup_n][0] = r;
            popup_rect[popup_n][1] = c;
            popup_rect[popup_n][2] = h;
            popup_rect[popup_n][3] = w;
            popup_n++;
        }
        overlay_dirty = 1;
        /* The shell may already have been painted over this frame.  Skipping
         * those cells now would leave the prompt there: the editor does not
         * draw them again.  A full redraw puts the popup back on top. */
        popup_redraw_editor();
        return;
    }
    if (strncmp(line, "LAYOUT ", 7) == 0)
    {
        int show = show_agent;

        sscanf(line + 7, "%d %d %d %d %d",
                &hole_row, &hole_col, &hole_h, &hole_w, &show_agent);
        overlay_on = show_agent && input_mode;
        send_agent_resize();
        overlay_dirty = 1;
        if (show != show_agent && editor_fd != INVALID_SOCKET)
            comp_write(editor_fd, "REDRAW\n", 7);
        return;
    }
    if (strcmp(line, "MODE input") == 0
            || strncmp(line, "MODE input ", 11) == 0)
    {
        char ack[32];
        int seq = line[10] == ' ' ? atoi(line + 11) : 0;
        int n;

        input_mode = 1;
        overlay_on = show_agent;
        overlay_dirty = 1;
        if (editor_fd != INVALID_SOCKET)
        {
            if (seq > 0)
                n = snprintf(ack, sizeof ack, "MODEOK %d\n", seq);
            else
                n = snprintf(ack, sizeof ack, "MODEOK\n");
            if (n > 0)
                comp_write(editor_fd, ack, (size_t)n);
        }
        return;
    }
    if (strcmp(line, "MODE standard") == 0)
    {
        input_mode = 0;
        overlay_on = 0;
        dump_agent_shadow();
        agent_shadow_due = 0;
        agent_shadow_ms = GetTickCount();
        return;
    }
    if (strncmp(line, "FOCUS ", 6) == 0)
    {
        focus_main = strcmp(line + 6, "main") == 0;
        focus_term = strcmp(line + 6, "term") == 0;
        /* The same cells are painted again, in color or in grey. */
        overlay_dirty = 1;
        return;
    }
    if (strncmp(line, "LAYOUTSHELL ", 12) == 0)
    {
        int show = show_shell;

        sscanf(line + 12, "%d %d %d %d %d",
                &shell_row, &shell_col, &shell_h, &shell_w, &show_shell);
        shell_overlay = show_shell && shell_input;
        send_shell_resize();
        overlay_dirty = 1;
        if (show != show_shell && editor_fd != INVALID_SOCKET)
            comp_write(editor_fd, "REDRAW\n", 7);
        return;
    }
    if (strcmp(line, "MODESHELL input") == 0
            || strncmp(line, "MODESHELL input ", 16) == 0)
    {
        char ack[32];
        int seq = line[15] == ' ' ? atoi(line + 16) : 0;
        int n;

        shell_input = 1;
        shell_overlay = show_shell;
        overlay_dirty = 1;
        if (editor_fd != INVALID_SOCKET)
        {
            if (seq > 0)
                n = snprintf(ack, sizeof ack, "SHELLMODEOK %d\n", seq);
            else
                n = snprintf(ack, sizeof ack, "SHELLMODEOK\n");
            if (n > 0)
                comp_write(editor_fd, ack, (size_t)n);
        }
        return;
    }
    if (strcmp(line, "MODESHELL standard") == 0)
    {
        shell_input = 0;
        shell_overlay = 0;
        dump_shell_shadow();
        shell_shadow_due = 0;
        shell_shadow_ms = GetTickCount();
        return;
    }
    if (strncmp(line, "STARTSHELL ", 11) == 0)
    {
        int rows = 0, cols = 0;

        if (sscanf(line + 11, "%d %d", &rows, &cols) != 2)
            return;
        spawn_shell(rows, cols);
        return;
    }
    if (strncmp(line, "START ", 6) == 0)
    {
        int rows = 0, cols = 0;
        char *cmd;

        if (sscanf(line + 6, "%d %d", &rows, &cols) != 2)
            return;
        cmd = strchr(line + 6, ' ');
        if (cmd != NULL)
            cmd = strchr(cmd + 1, ' ');
        spawn_agent(rows, cols, cmd != NULL ? cmd + 1 : "");
        return;
    }
    if (strcmp(line, "STOP") == 0 && agent_fd != INVALID_SOCKET)
        comp_write(agent_fd, "STOP\n", 5);
    if (strcmp(line, "STOPSHELL") == 0 && shell_fd != INVALID_SOCKET)
        comp_write(shell_fd, "STOP\n", 5);
}

    static void
handle_agent_line(char *line)
{
    if (strncmp(line, "HELLO agent ", 12) == 0)
    {
        send_agent_resize();
        return;
    }
    if (strncmp(line, "BEGINFRAME ", 11) == 0)
    {
        agent_building = 1;
        agent_build_nrows = 0;
        return;
    }
    if (strncmp(line, "ROW ", 4) == 0)
    {
        int r = atoi(line + 4);
        char *p = strchr(line + 4, ' ');

        if (r >= 0 && r < COMP_ROWS && p != NULL)
        {
            if (agent_building)
            {
                snprintf(agent_build[r], sizeof agent_build[r], "%s", p + 1);
                if (r + 1 > agent_build_nrows)
                    agent_build_nrows = r + 1;
            }
            else
            {
                snprintf(agent_rows[r], sizeof agent_rows[r], "%s", p + 1);
                if (r + 1 > agent_nrows)
                    agent_nrows = r + 1;
            }
        }
        return;
    }
    if (strcmp(line, "ENDFRAME") == 0)
    {
        if (agent_building)
        {
            int r;

            for (r = 0; r < agent_build_nrows; ++r)
                memcpy(agent_rows[r], agent_build[r], sizeof agent_rows[r]);
            agent_nrows = agent_build_nrows;
            agent_building = 0;
        }
        overlay_dirty = 1;
        if (!input_mode)
            agent_shadow_due = 1;
        return;
    }
    if (strncmp(line, "CURSOR ", 7) == 0)
    {
        int row = 0, col = 0, vis = 1;

        if (sscanf(line + 7, "%d %d %d", &row, &col, &vis) >= 2)
        {
            agent_cur_row = row;
            agent_cur_col = col;
            agent_cur_vis = vis;
            overlay_dirty = 1;
        }
        return;
    }
    if (strncmp(line, "TEXT ", 5) == 0)
    {
        int r = atoi(line + 5);
        char *p = strchr(line + 5, ' ');

        if (r >= 0 && r < COMP_ROWS && p != NULL)
            snprintf(agent_text[r], sizeof agent_text[r], "%s", p + 1);
        if (!input_mode)
            agent_shadow_due = 1;
        return;
    }
    if (strncmp(line, "EXIT ", 5) == 0 && editor_fd != INVALID_SOCKET)
    {
        char msg[64];
        int n = snprintf(msg, sizeof msg, "AGENTEXIT %s\n", line + 5);

        comp_write(editor_fd, msg, (size_t)n);
        overlay_on = 0;
        if (agent_proc != NULL)
        {
            CloseHandle(agent_proc);
            agent_proc = NULL;
        }
    }
}

    static void
handle_shell_line(char *line)
{
    if (strncmp(line, "HELLO shell ", 12) == 0)
    {
        send_shell_resize();
        return;
    }
    if (strncmp(line, "BEGINFRAME ", 11) == 0)
    {
        shell_building = 1;
        shell_build_nrows = 0;
        return;
    }
    if (strncmp(line, "ROW ", 4) == 0)
    {
        int r = atoi(line + 4);
        char *p = strchr(line + 4, ' ');

        if (r >= 0 && r < COMP_ROWS && p != NULL)
        {
            if (shell_building)
            {
                snprintf(shell_build[r], sizeof shell_build[r], "%s", p + 1);
                if (r + 1 > shell_build_nrows)
                    shell_build_nrows = r + 1;
            }
            else
            {
                snprintf(shell_rows[r], sizeof shell_rows[r], "%s", p + 1);
                if (r + 1 > shell_nrows)
                    shell_nrows = r + 1;
            }
        }
        return;
    }
    if (strcmp(line, "ENDFRAME") == 0)
    {
        if (shell_building)
        {
            int r;

            for (r = 0; r < shell_build_nrows; ++r)
                memcpy(shell_rows[r], shell_build[r], sizeof shell_rows[r]);
            shell_nrows = shell_build_nrows;
            shell_building = 0;
        }
        overlay_dirty = 1;
        if (!shell_overlay)
            shell_shadow_due = 1;
        return;
    }
    if (strncmp(line, "CURSOR ", 7) == 0)
    {
        int row = 0, col = 0, vis = 1;

        if (sscanf(line + 7, "%d %d %d", &row, &col, &vis) >= 2)
        {
            shell_cur_row = row;
            shell_cur_col = col;
            shell_cur_vis = vis;
            overlay_dirty = 1;
        }
        return;
    }
    if (strncmp(line, "TEXT ", 5) == 0)
    {
        int r = atoi(line + 5);
        char *p = strchr(line + 5, ' ');

        if (r >= 0 && r < COMP_ROWS && p != NULL)
            snprintf(shell_text[r], sizeof shell_text[r], "%s", p + 1);
        if (!shell_overlay)
            shell_shadow_due = 1;
        return;
    }
    if (strncmp(line, "EXIT ", 5) == 0 && editor_fd != INVALID_SOCKET)
    {
        char msg[64];
        int n = snprintf(msg, sizeof msg, "SHELLEXIT %s\n", line + 5);

        comp_write(editor_fd, msg, (size_t)n);
        shell_overlay = 0;
        shell_input = 0;
        if (shell_fd != INVALID_SOCKET)
        {
            closesocket(shell_fd);
            shell_fd = INVALID_SOCKET;
            sh_line_len = 0;
        }
        if (shell_proc != NULL)
        {
            CloseHandle(shell_proc);
            shell_proc = NULL;
        }
    }
}

#define CL_EDITOR 0
#define CL_AGENT  1
#define CL_SHELL  2

    static void
feed_client(int role, char *buf, int n)
{
    char *line;
    int *line_len;
    int i;

    if (role == CL_AGENT)
    {
        line = ag_line;
        line_len = &ag_line_len;
    }
    else if (role == CL_SHELL)
    {
        line = sh_line;
        line_len = &sh_line_len;
    }
    else
    {
        line = ed_line;
        line_len = &ed_line_len;
    }
    for (i = 0; i < n; ++i)
    {
        if (role == CL_EDITOR && ed_key_need > 0)
        {
            ed_key_buf[ed_key_got++] = buf[i];
            if (ed_key_got >= ed_key_need)
            {
                if (ed_key_shell)
                    send_shell_keys(ed_key_buf, ed_key_got);
                else
                    send_agent_keys(ed_key_buf, ed_key_got);
                ed_key_need = 0;
                ed_key_got = 0;
            }
            continue;
        }
        if (buf[i] == '\n')
        {
            line[*line_len] = '\0';
            if (role == CL_AGENT)
                handle_agent_line(line);
            else if (role == CL_SHELL)
                handle_shell_line(line);
            else
                handle_editor_line(line);
            *line_len = 0;
        }
        else if (*line_len + 1 < COMP_LINE)
            line[(*line_len)++] = buf[i];
    }
}

    static void
read_client(SOCKET *fdp, int role)
{
    char buf[4096];

    if (*fdp == INVALID_SOCKET)
        return;
    for (;;)
    {
        int n = recv(*fdp, buf, sizeof buf, 0);

        if (n < 0)
        {
            if (WSAGetLastError() == WSAEWOULDBLOCK)
                return;
            return;
        }
        if (n == 0)
        {
            closesocket(*fdp);
            *fdp = INVALID_SOCKET;
            return;
        }
        feed_client(role, buf, n);
    }
}

    static int
hello_ok(char *line, const char *who)
{
    size_t n = strlen(who);

    if (strncmp(line, "HELLO ", 6) != 0)
        return 0;
    if (strncmp(line + 6, who, n) != 0 || line[6 + n] != ' ')
        return 0;
    return strcmp(line + 7 + n, comp_token) == 0;
}

    static void
drop_pending(int idx)
{
    int i;

    if (idx < 0 || idx >= pending_n)
        return;
    if (pending_fd[idx] != INVALID_SOCKET)
        closesocket(pending_fd[idx]);
    for (i = idx; i < pending_n - 1; ++i)
    {
        pending_fd[i] = pending_fd[i + 1];
        pend_len[i] = pend_len[i + 1];
        memcpy(pend_line[i], pend_line[i + 1], sizeof pend_line[i]);
    }
    pending_n--;
    if (pending_n >= 0 && pending_n < 4)
    {
        pending_fd[pending_n] = INVALID_SOCKET;
        pend_len[pending_n] = 0;
        pend_line[pending_n][0] = '\0';
    }
}

    static void
read_pending(int idx)
{
    char buf[256];
    int n;
    int i;
    SOCKET fd;
    int role = -1;

    if (idx < 0 || idx >= pending_n || pending_fd[idx] == INVALID_SOCKET)
        return;
    n = recv(pending_fd[idx], buf, sizeof buf, 0);
    if (n < 0)
        return;
    if (n == 0)
    {
        drop_pending(idx);
        return;
    }
    for (i = 0; i < n; ++i)
    {
        if (buf[i] != '\n')
        {
            if (pend_len[idx] + 1 < (int)sizeof pend_line[idx])
                pend_line[idx][pend_len[idx]++] = buf[i];
            continue;
        }
        pend_line[idx][pend_len[idx]] = '\0';
        fd = pending_fd[idx];
        pending_fd[idx] = INVALID_SOCKET;
        {
            char hello[128];

            snprintf(hello, sizeof hello, "%s", pend_line[idx]);
            if (hello_ok(hello, "editor") && editor_fd == INVALID_SOCKET)
            {
                editor_fd = fd;
                role = CL_EDITOR;
            }
            else if (hello_ok(hello, "agent") && agent_fd == INVALID_SOCKET)
            {
                agent_fd = fd;
                role = CL_AGENT;
            }
            else if (hello_ok(hello, "shell") && shell_fd == INVALID_SOCKET)
            {
                shell_fd = fd;
                role = CL_SHELL;
            }
            else
                closesocket(fd);
            drop_pending(idx);
            if (role == CL_EDITOR)
                handle_editor_line(hello);
            else if (role == CL_AGENT)
                handle_agent_line(hello);
            else if (role == CL_SHELL)
                handle_shell_line(hello);
        }
        if (i + 1 < n && role >= 0)
            feed_client(role, buf + i + 1, n - i - 1);
        return;
    }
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
    char inbuf[COMP_BUF];
    char outbuf[COMP_BUF];
    DWORD hold_tick = 0;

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

    for (;;)
    {
        int nr = rows, nc = cols;
        DWORD avail = 0;
        DWORD n = 0;
        fd_set rf;
        struct timeval tv;
        SOCKET maxfd = 0;
        int pi_idx;
        int editor_out = 0;

        if (WaitForSingleObject(editor_proc, 0) == WAIT_OBJECT_0)
            break;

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
        }

        FD_ZERO(&rf);
        if (listen_fd != INVALID_SOCKET)
        {
            FD_SET(listen_fd, &rf);
            if (listen_fd > maxfd)
                maxfd = listen_fd;
        }
        if (editor_fd != INVALID_SOCKET)
        {
            FD_SET(editor_fd, &rf);
            if (editor_fd > maxfd)
                maxfd = editor_fd;
        }
        if (agent_fd != INVALID_SOCKET)
        {
            FD_SET(agent_fd, &rf);
            if (agent_fd > maxfd)
                maxfd = agent_fd;
        }
        if (shell_fd != INVALID_SOCKET)
        {
            FD_SET(shell_fd, &rf);
            if (shell_fd > maxfd)
                maxfd = shell_fd;
        }
        for (pi_idx = 0; pi_idx < pending_n; ++pi_idx)
        {
            if (pending_fd[pi_idx] == INVALID_SOCKET)
                continue;
            FD_SET(pending_fd[pi_idx], &rf);
            if (pending_fd[pi_idx] > maxfd)
                maxfd = pending_fd[pi_idx];
        }
        tv.tv_sec = 0;
        tv.tv_usec = (shell_esc_hold || mouse_hold_len > 0) ? 50000 : 20000;
        if (maxfd > 0)
            select((int)maxfd + 1, &rf, NULL, NULL, &tv);
        else
            Sleep(20);

        if (listen_fd != INVALID_SOCKET && FD_ISSET(listen_fd, &rf))
        {
            SOCKET cfd = accept(listen_fd, NULL, NULL);

            if (cfd != INVALID_SOCKET)
            {
                sock_nonblock(cfd);
                if (pending_n < 4)
                {
                    pending_fd[pending_n] = cfd;
                    pend_len[pending_n] = 0;
                    pend_line[pending_n][0] = '\0';
                    pending_n++;
                }
                else
                    closesocket(cfd);
            }
        }
        if (editor_fd != INVALID_SOCKET && FD_ISSET(editor_fd, &rf))
            read_client(&editor_fd, CL_EDITOR);
        if (agent_fd != INVALID_SOCKET && FD_ISSET(agent_fd, &rf))
            read_client(&agent_fd, CL_AGENT);
        if (shell_fd != INVALID_SOCKET && FD_ISSET(shell_fd, &rf))
            read_client(&shell_fd, CL_SHELL);
        {
            int idx = 0;

            while (idx < pending_n)
            {
                int before = pending_n;

                if (pending_fd[idx] != INVALID_SOCKET
                        && FD_ISSET(pending_fd[idx], &rf))
                    read_pending(idx);
                if (pending_n == before)
                    idx++;
            }
        }
        flush_shadows();

        if (mouse_hold_len > 0)
        {
            DWORD now = GetTickCount();

            if (hold_tick == 0)
                hold_tick = now;
            else if (now - hold_tick >= 50)
            {
                int agent_keys = input_mode && focus_main && show_agent
                    && agent_fd != INVALID_SOCKET;
                int shell_keys = shell_input && focus_term && show_shell
                    && shell_fd != INVALID_SOCKET;

                if (mouse_hold_len == 1 && (unsigned char)mouse_hold[0] == 0x1b
                        && shell_keys)
                {
                    mouse_hold_len = 0;
                    shell_input = 0;
                    shell_overlay = 0;
                    dump_shell_shadow();
                    if (editor_fd != INVALID_SOCKET)
                        comp_write(editor_fd, "LEAVESHELL\n", 11);
                }
                else
                {
                    char held[64];
                    int hn = mouse_hold_len;
                    DWORD wrote = 0;

                    memcpy(held, mouse_hold, (size_t)hn);
                    mouse_hold_len = 0;
                    if (agent_keys)
                        send_agent_keys(held, hn);
                    else if (shell_keys)
                        send_shell_keys(held, hn);
                    else if (ed_in != NULL)
                        WriteFile(ed_in, held, (DWORD)hn, &wrote, NULL);
                }
                hold_tick = 0;
            }
        }
        else
            hold_tick = 0;

        if (WaitForSingleObject(host_in, 0) == WAIT_OBJECT_0)
        {
            if (ReadFile(host_in, inbuf, sizeof inbuf, &n, NULL) && n > 0)
            {
                char edkeys[COMP_BUF];
                int edn = 0;
                DWORD wrote = 0;

                route_stdin(inbuf, (int)n, edkeys, &edn);
                if (edn > 0 && ed_in != NULL)
                    WriteFile(ed_in, edkeys, (DWORD)edn, &wrote, NULL);
            }
        }

        if (ed_out != NULL)
        {
            for (;;)
            {
                avail = 0;
                if (!PeekNamedPipe(ed_out, NULL, 0, NULL, &avail, NULL)
                        || avail == 0)
                    break;
                if (avail > sizeof outbuf)
                    avail = sizeof outbuf;
                if (!ReadFile(ed_out, outbuf, avail, &n, NULL) || n == 0)
                    break;
                host_write(outbuf, (size_t)n);
                editor_out = 1;
            }
        }
        if ((overlay_dirty || editor_out) && host_esc == 0)
        {
            DWORD more = 0;

            /* Paint only after the editor pipe is idle.  A redraw that is
             * still arriving must not be covered by the helper overlay. */
            if (ed_out != NULL
                    && PeekNamedPipe(ed_out, NULL, 0, NULL, &more, NULL)
                    && more > 0)
                overlay_dirty = 1;
            else
            {
                overlay_paint();
                overlay_dirty = 0;
                editor_out = 0;
            }
        }
        else if (editor_out)
            overlay_dirty = 1;
    }

    for (;;)
    {
        DWORD avail = 0;
        DWORD n = 0;

        if (ed_out == NULL
                || !PeekNamedPipe(ed_out, NULL, 0, NULL, &avail, NULL)
                || avail == 0)
            break;
        if (avail > sizeof outbuf)
            avail = sizeof outbuf;
        if (!ReadFile(ed_out, outbuf, avail, &n, NULL) || n == 0)
            break;
        host_write(outbuf, (size_t)n);
    }

    {
        DWORD code = 1;

        if (GetExitCodeProcess(editor_proc, &code))
            status = (int)code;
    }
    if (agent_proc != NULL)
        TerminateProcess(agent_proc, 1);
    if (shell_proc != NULL)
        TerminateProcess(shell_proc, 1);
    if (ed_hpc != NULL)
        pClosePseudoConsole(ed_hpc);
    if (ed_in != NULL)
        CloseHandle(ed_in);
    if (ed_out != NULL)
        CloseHandle(ed_out);
    if (editor_proc != NULL)
        CloseHandle(editor_proc);
    if (listen_fd != INVALID_SOCKET)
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
