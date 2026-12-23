/* vi:set ts=4 sw=4 et:
 *
 * aVim Agent helper.
 *
 * The compositor starts this process.  It runs the harness on a pty, parses
 * the output with libvterm, and sends dirty rows to the compositor.  Keys
 * and resize come back on the same socket.  The editor never reads this pty.
 */

#ifndef _WIN32
# define _GNU_SOURCE
#endif

#include "vim.h"
#include "avimagent.h"

#include "libvterm/include/vterm.h"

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
# ifndef PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE
#  define PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE 0x00020016
# endif
# ifndef EXTENDED_STARTUPINFO_PRESENT
#  define EXTENDED_STARTUPINFO_PRESENT 0x00080000
# endif
#else
# include <arpa/inet.h>
# include <errno.h>
# include <fcntl.h>
# include <netinet/in.h>
# include <signal.h>
# include <sys/ioctl.h>
# include <sys/select.h>
# include <sys/socket.h>
# include <sys/time.h>
# include <sys/wait.h>
# include <termios.h>
# include <unistd.h>
extern char **environ;
#endif

#define AG_BUF 65536

    int
avimagent_wanted(int argc, char **argv)
{
    int i;

    for (i = 1; i < argc; ++i)
        if (strcmp(argv[i], "--avim-agent") == 0)
            return 1;
    return 0;
}

    static int
utf32_utf8(unsigned int c, char *out)
{
    if (c < 0x80)
    {
        out[0] = (char)c;
        return 1;
    }
    if (c < 0x800)
    {
        out[0] = (char)(0xc0 | (c >> 6));
        out[1] = (char)(0x80 | (c & 0x3f));
        return 2;
    }
    if (c < 0x10000)
    {
        out[0] = (char)(0xe0 | (c >> 12));
        out[1] = (char)(0x80 | ((c >> 6) & 0x3f));
        out[2] = (char)(0x80 | (c & 0x3f));
        return 3;
    }
    out[0] = (char)(0xf0 | (c >> 18));
    out[1] = (char)(0x80 | ((c >> 12) & 0x3f));
    out[2] = (char)(0x80 | ((c >> 6) & 0x3f));
    out[3] = (char)(0x80 | (c & 0x3f));
    return 4;
}

    static void
cell_sgr(VTermScreen *screen, VTermScreenCell *cell, char *buf, size_t buflen)
{
    VTermColor fg = cell->fg;
    VTermColor bg = cell->bg;
    int n = 0;

    vterm_screen_convert_color_to_rgb(screen, &fg);
    vterm_screen_convert_color_to_rgb(screen, &bg);
    n = snprintf(buf, buflen, "\033[0");
    if (cell->attrs.bold)
        n += snprintf(buf + n, buflen - (size_t)n, ";1");
    if (cell->attrs.italic)
        n += snprintf(buf + n, buflen - (size_t)n, ";3");
    if (cell->attrs.underline)
        n += snprintf(buf + n, buflen - (size_t)n, ";4");
    if (cell->attrs.reverse)
        n += snprintf(buf + n, buflen - (size_t)n, ";7");
    n += snprintf(buf + n, buflen - (size_t)n, ";38;2;%u;%u;%u;48;2;%u;%u;%um",
            fg.red, fg.green, fg.blue,
            bg.red, bg.green, bg.blue);
    (void)n;
}

    static void
row_payload(VTermScreen *screen, int row, int cols, char *out, size_t outlen,
        char *plain, size_t plainlen)
{
    int col;
    size_t u = 0;
    size_t p = 0;

    out[0] = '\0';
    plain[0] = '\0';
    for (col = 0; col < cols; ++col)
    {
        VTermPos pos;
        VTermScreenCell cell;
        char sgr[80];
        char ch[8];
        int n, i;

        pos.row = row;
        pos.col = col;
        memset(&cell, 0, sizeof cell);
        vterm_screen_get_cell(screen, pos, &cell);
        if (cell.width == 0)
            continue;
        cell_sgr(screen, &cell, sgr, sizeof sgr);
        n = (int)strlen(sgr);
        if (u + (size_t)n + 8 < outlen)
        {
            memcpy(out + u, sgr, (size_t)n);
            u += (size_t)n;
        }
        if (cell.chars[0] == 0 || cell.chars[0] == (unsigned int)-1)
        {
            ch[0] = ' ';
            n = 1;
        }
        else
        {
            n = 0;
            for (i = 0; i < VTERM_MAX_CHARS_PER_CELL && cell.chars[i] != 0; ++i)
                n += utf32_utf8(cell.chars[i], ch + n);
        }
        if (u + (size_t)n < outlen)
        {
            memcpy(out + u, ch, (size_t)n);
            u += (size_t)n;
        }
        if (p + (size_t)n < plainlen)
        {
            memcpy(plain + p, ch, (size_t)n);
            p += (size_t)n;
        }
        if (cell.width == 2)
            ++col;
    }
    if (u < outlen)
        out[u] = '\0';
    if (p < plainlen)
        plain[p] = '\0';
}

#ifndef _WIN32

static VTerm *ag_vt;
static VTermScreen *ag_screen;
static int ag_master = -1;
static int ag_sock = -1;
static pid_t ag_pid = -1;
static int ag_rows = 24;
static int ag_cols = 80;
static int ag_dirty = 1;
static volatile sig_atomic_t ag_chld;

    static void
ag_on_chld(int sig)
{
    (void)sig;
    ag_chld = 1;
}

    static int
ag_write_all(int fd, const char *buf, size_t len)
{
    size_t off = 0;

    if (fd < 0 || len == 0)
        return 0;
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
            return -1;
        }
        if (n == 0)
            return -1;
        off += (size_t)n;
    }
    return 0;
}

    static void
ag_reply(const char *s, size_t len, void *user)
{
    (void)user;
    if (ag_master >= 0 && len > 0)
        (void)ag_write_all(ag_master, s, len);
}

    static int
ag_connect(void)
{
    const char *port_s = getenv("AVIM_COMP_PORT");
    const char *token = getenv("AVIM_COMP_TOKEN");
    struct sockaddr_in addr;
    int fd;
    char hello[128];
    int port;

    if (port_s == NULL || token == NULL)
        return -1;
    port = atoi(port_s);
    if (port <= 0)
        return -1;
    fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0)
        return -1;
    memset(&addr, 0, sizeof addr);
    addr.sin_family = AF_INET;
    addr.sin_port = htons((unsigned short)port);
    addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    if (connect(fd, (struct sockaddr *)&addr, sizeof addr) != 0)
    {
        close(fd);
        return -1;
    }
    {
        const char *role = getenv("AVIM_HELPER_ROLE");

        if (role != NULL && strcmp(role, "shell") == 0)
            snprintf(hello, sizeof hello, "HELLO shell %s\n", token);
        else
            snprintf(hello, sizeof hello, "HELLO agent %s\n", token);
    }
    {
        size_t off = 0;
        size_t hlen = strlen(hello);

        while (off < hlen)
        {
            ssize_t n = write(fd, hello + off, hlen - off);

            if (n < 0)
            {
                if (errno == EINTR)
                    continue;
                close(fd);
                return -1;
            }
            if (n == 0)
            {
                close(fd);
                return -1;
            }
            off += (size_t)n;
        }
    }
    return fd;
}

    static int
ag_open_pty(int rows, int cols)
{
    int m, s;
    char *name;
    struct winsize ws;
    const char *shell;
    const char *cmd;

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
    cmd = getenv("AVIM_AGENT_CMD");
    shell = getenv("SHELL");
    if (shell == NULL || *shell == '\0')
        shell = "/bin/sh";
    if (cmd == NULL)
        cmd = "";
    ag_pid = fork();
    if (ag_pid < 0)
    {
        close(s);
        close(m);
        return -1;
    }
    if (ag_pid == 0)
    {
        (void)setsid();
        (void)ioctl(s, TIOCSCTTY, 0);
        (void)dup2(s, 0);
        (void)dup2(s, 1);
        (void)dup2(s, 2);
        if (s > 2)
            close(s);
        close(m);
        {
            const char *role = getenv("AVIM_HELPER_ROLE");

            if (role != NULL && strcmp(role, "shell") == 0)
                execl(shell, shell, (char *)NULL);
            else
                execl(shell, shell, "-c", cmd, (char *)NULL);
        }
        _exit(127);
    }
    close(s);
    ag_master = m;
    return 0;
}

    static void
ag_send_frame(void)
{
    char line[AG_BUF];
    char plain[AG_BUF];
    char msg[AG_BUF + 64];
    VTermPos cur;
    int r;
    int n;

    if (ag_sock < 0 || ag_screen == NULL)
        return;
    n = snprintf(msg, sizeof msg, "BEGINFRAME %d %d\n", ag_rows, ag_cols);
    if (ag_write_all(ag_sock, msg, (size_t)n) < 0)
        return;
    for (r = 0; r < ag_rows; ++r)
    {
        row_payload(ag_screen, r, ag_cols, line, sizeof line, plain, sizeof plain);
        n = snprintf(msg, sizeof msg, "ROW %d %s\n", r, line);
        if (ag_write_all(ag_sock, msg, (size_t)n) < 0)
            return;
        n = snprintf(msg, sizeof msg, "TEXT %d %s\n", r, plain);
        if (ag_write_all(ag_sock, msg, (size_t)n) < 0)
            return;
    }
    vterm_state_get_cursorpos(vterm_obtain_state(ag_vt), &cur);
    n = snprintf(msg, sizeof msg, "CURSOR %d %d %d\nENDFRAME\n", cur.row, cur.col,
            vterm_state_get_cursorvisible(vterm_obtain_state(ag_vt)) ? 1 : 0);
    if (ag_write_all(ag_sock, msg, (size_t)n) < 0)
        return;
    ag_dirty = 0;
}

    static void
ag_resize(int rows, int cols)
{
    struct winsize ws;

    if (rows < 1)
        rows = 1;
    if (cols < 1)
        cols = 1;
    ag_rows = rows;
    ag_cols = cols;
    if (ag_vt != NULL)
        vterm_set_size(ag_vt, rows, cols);
    if (ag_master >= 0)
    {
        ws.ws_row = (unsigned short)rows;
        ws.ws_col = (unsigned short)cols;
        ws.ws_xpixel = 0;
        ws.ws_ypixel = 0;
        ioctl(ag_master, TIOCSWINSZ, &ws);
        if (ag_pid > 1)
            kill(ag_pid, SIGWINCH);
    }
    ag_dirty = 1;
}

    static int ag_key_need = 0;
    static char ag_key_buf[AG_BUF];
    static int ag_key_got = 0;

    static void
ag_handle_line(char *line)
{
    if (strncmp(line, "RESIZE ", 7) == 0)
    {
        int rows = 0, cols = 0;

        if (sscanf(line + 7, "%d %d", &rows, &cols) == 2)
            ag_resize(rows, cols);
    }
    else if (strncmp(line, "KEY ", 4) == 0)
    {
        int n = atoi(line + 4);

        if (n < 0)
            n = 0;
        if (n > AG_BUF)
            n = AG_BUF;
        ag_key_need = n;
        ag_key_got = 0;
        if (n == 0)
            ag_key_need = 0;
    }
    else if (strcmp(line, "STOP") == 0)
    {
        if (ag_pid > 1)
            kill(ag_pid, SIGTERM);
    }
}

    static void
agent_unix(void)
{
    const char *rows_s = getenv("AVIM_AGENT_ROWS");
    const char *cols_s = getenv("AVIM_AGENT_COLS");
    char inbuf[AG_BUF];
    char line[AG_BUF];
    int line_len = 0;
    int status = 1;

    if (rows_s != NULL)
        ag_rows = atoi(rows_s);
    if (cols_s != NULL)
        ag_cols = atoi(cols_s);
    if (ag_rows < 1)
        ag_rows = 1;
    if (ag_cols < 1)
        ag_cols = 1;

    ag_sock = ag_connect();
    if (ag_sock < 0)
        exit(127);
    if (ag_open_pty(ag_rows, ag_cols) != 0)
        exit(127);

    ag_vt = vterm_new(ag_rows, ag_cols);
    if (ag_vt == NULL)
        exit(127);
    vterm_set_utf8(ag_vt, 1);
    vterm_output_set_callback(ag_vt, ag_reply, NULL);
    ag_screen = vterm_obtain_screen(ag_vt);
    vterm_screen_enable_altscreen(ag_screen, 1);
    {
        VTermColor fg, bg;

        vterm_color_rgb(&fg, 240, 240, 240);
        vterm_color_rgb(&bg, 0x16, 0x18, 0x1d);
        vterm_screen_set_default_colors(ag_screen, &fg, &bg);
    }
    vterm_screen_reset(ag_screen, 1);

    signal(SIGCHLD, ag_on_chld);
    fcntl(ag_master, F_SETFL, fcntl(ag_master, F_GETFL) | O_NONBLOCK);
    fcntl(ag_sock, F_SETFL, fcntl(ag_sock, F_GETFL) | O_NONBLOCK);

    while (ag_pid > 0)
    {
        fd_set rf;
        int maxfd = ag_master;
        struct timeval tv;
        int pr;

        if (ag_chld)
        {
            int st = 0;
            pid_t w = waitpid(ag_pid, &st, WNOHANG);

            ag_chld = 0;
            if (w == ag_pid)
            {
                if (WIFEXITED(st))
                    status = WEXITSTATUS(st);
                else if (WIFSIGNALED(st))
                    status = 128 + WTERMSIG(st);
                ag_pid = -1;
                break;
            }
        }
        FD_ZERO(&rf);
        FD_SET(ag_master, &rf);
        FD_SET(ag_sock, &rf);
        if (ag_sock > maxfd)
            maxfd = ag_sock;
        tv.tv_sec = 0;
        tv.tv_usec = 50000;
        pr = select(maxfd + 1, &rf, NULL, NULL, &tv);
        if (pr < 0)
        {
            if (errno == EINTR)
                continue;
            break;
        }
        if (FD_ISSET(ag_master, &rf))
        {
            for (;;)
            {
                ssize_t n = read(ag_master, inbuf, sizeof inbuf);

                if (n > 0)
                {
                    vterm_input_write(ag_vt, inbuf, (size_t)n);
                    ag_dirty = 1;
                    continue;
                }
                if (n < 0 && errno == EINTR)
                    continue;
                break;
            }
        }
        if (FD_ISSET(ag_sock, &rf))
        {
            int sock_closed = 0;

            for (;;)
            {
                ssize_t n = read(ag_sock, inbuf, sizeof inbuf);
                int i;

                if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK
                            || errno == EINTR))
                    break;
                if (n <= 0)
                {
                    sock_closed = 1;
                    break;
                }
                for (i = 0; i < (int)n; ++i)
                {
                    if (ag_key_need > 0)
                    {
                        ag_key_buf[ag_key_got++] = inbuf[i];
                        if (ag_key_got >= ag_key_need)
                        {
                            if (ag_master >= 0
                                    && ag_write_all(ag_master, ag_key_buf,
                                        (size_t)ag_key_need) < 0)
                                break;
                            ag_key_need = 0;
                            ag_key_got = 0;
                        }
                        continue;
                    }
                    if (inbuf[i] == '\n')
                    {
                        line[line_len] = '\0';
                        ag_handle_line(line);
                        line_len = 0;
                    }
                    else if (line_len + 1 < (int)sizeof line)
                        line[line_len++] = inbuf[i];
                }
            }
            if (sock_closed)
                break;
        }
        /* Publish after the pty goes quiet, so a redraw that is still
         * arriving is not painted half-finished.  Keys still wake the wait.
         * A continuous burst is published within 16 ms. */
        if (ag_dirty && !vterm_screen_sync_active(ag_screen))
        {
            struct timeval began, now;
            int ready = 0;

            gettimeofday(&began, NULL);
            while (!ready)
            {
                fd_set cf;
                int cmax = ag_master;
                struct timeval tv;
                long elapsed;

                FD_ZERO(&cf);
                FD_SET(ag_master, &cf);
                FD_SET(ag_sock, &cf);
                if (ag_sock > cmax)
                    cmax = ag_sock;
                tv.tv_sec = 0;
                tv.tv_usec = 2000;
                pr = select(cmax + 1, &cf, NULL, NULL, &tv);
                gettimeofday(&now, NULL);
                elapsed = (long)(now.tv_sec - began.tv_sec) * 1000
                    + (now.tv_usec - began.tv_usec) / 1000;
                if (pr > 0 && FD_ISSET(ag_sock, &cf))
                    break;
                if (pr > 0 && FD_ISSET(ag_master, &cf))
                {
                    for (;;)
                    {
                        ssize_t n = read(ag_master, inbuf, sizeof inbuf);

                        if (n > 0)
                        {
                            vterm_input_write(ag_vt, inbuf, (size_t)n);
                            ag_dirty = 1;
                            continue;
                        }
                        if (n < 0 && errno == EINTR)
                            continue;
                        break;
                    }
                    if (elapsed < 16)
                        continue;
                }
                if (pr == 0 || pr < 0 || elapsed >= 16)
                    ready = 1;
            }
            if (ready && !vterm_screen_sync_active(ag_screen))
                ag_send_frame();
        }
    }

    {
        char msg[64];
        int n = snprintf(msg, sizeof msg, "EXIT %d\n", status);

        if (ag_write_all(ag_sock, msg, (size_t)n) < 0)
            status = 1;
    }
    if (ag_vt != NULL)
        vterm_free(ag_vt);
    if (ag_master >= 0)
        close(ag_master);
    if (ag_sock >= 0)
        close(ag_sock);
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
static VTerm *ag_vt;
static VTermScreen *ag_screen;
static HANDLE ag_in = NULL;
static HANDLE ag_out = NULL;
static HPCON ag_hpc = NULL;
static HANDLE ag_proc = NULL;
static SOCKET ag_sock = INVALID_SOCKET;
static int ag_rows = 24;
static int ag_cols = 80;
static int ag_dirty = 1;
static int ag_key_need = 0;
static char ag_key_buf[AG_BUF];
static int ag_key_got = 0;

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
ag_reply(const char *s, size_t len, void *user)
{
    DWORD wrote = 0;

    (void)user;
    if (ag_in != NULL && len > 0)
        WriteFile(ag_in, s, (DWORD)len, &wrote, NULL);
}

    static int
ag_send(const char *s, int n)
{
    int off = 0;

    if (ag_sock == INVALID_SOCKET || n <= 0)
        return -1;
    while (off < n)
    {
        int w = send(ag_sock, s + off, n - off, 0);

        if (w == SOCKET_ERROR)
        {
            int err = WSAGetLastError();

            if (err == WSAEWOULDBLOCK)
            {
                fd_set wf;
                struct timeval tv;

                FD_ZERO(&wf);
                FD_SET(ag_sock, &wf);
                tv.tv_sec = 0;
                tv.tv_usec = 50000;
                (void)select(0, NULL, &wf, NULL, &tv);
                continue;
            }
            return -1;
        }
        if (w == 0)
            return -1;
        off += w;
    }
    return 0;
}

    static int
ag_connect(void)
{
    const char *port_s = getenv("AVIM_COMP_PORT");
    const char *token = getenv("AVIM_COMP_TOKEN");
    struct sockaddr_in addr;
    SOCKET fd;
    char hello[128];
    int port;
    WSADATA wsa;
    u_long nb = 1;

    if (port_s == NULL || token == NULL)
        return -1;
    port = atoi(port_s);
    if (port <= 0)
        return -1;
    if (WSAStartup(MAKEWORD(2, 2), &wsa) != 0)
        return -1;
    fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd == INVALID_SOCKET)
        return -1;
    memset(&addr, 0, sizeof addr);
    addr.sin_family = AF_INET;
    addr.sin_port = htons((unsigned short)port);
    addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    if (connect(fd, (struct sockaddr *)&addr, sizeof addr) != 0)
    {
        closesocket(fd);
        return -1;
    }
    {
        const char *role = getenv("AVIM_HELPER_ROLE");

        if (role != NULL && strcmp(role, "shell") == 0)
            snprintf(hello, sizeof hello, "HELLO shell %s\n", token);
        else
            snprintf(hello, sizeof hello, "HELLO agent %s\n", token);
    }
    if (send(fd, hello, (int)strlen(hello), 0) < 0)
    {
        closesocket(fd);
        return -1;
    }
    ioctlsocket(fd, FIONBIO, &nb);
    ag_sock = fd;
    return 0;
}

    static int
ag_open_conpty(int rows, int cols)
{
    HANDLE in_r = NULL, in_w = NULL, out_r = NULL, out_w = NULL;
    SECURITY_ATTRIBUTES sa;
    COORD sz;
    STARTUPINFOEXA si;
    SIZE_T attr = 0;
    PROCESS_INFORMATION pi;
    char cmd[4096];
    const char *shell;
    const char *job;
    const char *role;

    if (!load_conpty())
        return -1;
    memset(&sa, 0, sizeof sa);
    sa.nLength = sizeof sa;
    sa.bInheritHandle = TRUE;
    if (!CreatePipe(&in_r, &in_w, &sa, 0) || !CreatePipe(&out_r, &out_w, &sa, 0))
        return -1;
    SetHandleInformation(in_w, HANDLE_FLAG_INHERIT, 0);
    SetHandleInformation(out_r, HANDLE_FLAG_INHERIT, 0);
    sz.X = (SHORT)cols;
    sz.Y = (SHORT)rows;
    if (FAILED(pCreatePseudoConsole(sz, in_r, out_w, 0, &ag_hpc)))
    {
        CloseHandle(in_r);
        CloseHandle(in_w);
        CloseHandle(out_r);
        CloseHandle(out_w);
        return -1;
    }
    CloseHandle(in_r);
    CloseHandle(out_w);

    shell = getenv("COMSPEC");
    if (shell == NULL || *shell == '\0')
        shell = "cmd.exe";
    role = getenv("AVIM_HELPER_ROLE");
    job = getenv("AVIM_AGENT_CMD");
    if (role != NULL && strcmp(role, "shell") == 0)
        snprintf(cmd, sizeof cmd, "\"%s\"", shell);
    else
        snprintf(cmd, sizeof cmd, "\"%s\" /c %s", shell, job != NULL ? job : "");

    memset(&si, 0, sizeof si);
    si.StartupInfo.cb = sizeof si;
    InitializeProcThreadAttributeList(NULL, 1, 0, &attr);
    si.lpAttributeList = malloc(attr);
    if (si.lpAttributeList == NULL
            || !InitializeProcThreadAttributeList(si.lpAttributeList, 1, 0, &attr)
            || !UpdateProcThreadAttribute(si.lpAttributeList, 0,
                PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE, ag_hpc, sizeof ag_hpc,
                NULL, NULL))
    {
        if (si.lpAttributeList != NULL)
            free(si.lpAttributeList);
        CloseHandle(in_w);
        CloseHandle(out_r);
        return -1;
    }
    memset(&pi, 0, sizeof pi);
    if (!CreateProcessA(NULL, cmd, NULL, NULL, FALSE,
                EXTENDED_STARTUPINFO_PRESENT, NULL, NULL,
                &si.StartupInfo, &pi))
    {
        DeleteProcThreadAttributeList(si.lpAttributeList);
        free(si.lpAttributeList);
        CloseHandle(in_w);
        CloseHandle(out_r);
        return -1;
    }
    DeleteProcThreadAttributeList(si.lpAttributeList);
    free(si.lpAttributeList);
    CloseHandle(pi.hThread);
    ag_in = in_w;
    ag_out = out_r;
    ag_proc = pi.hProcess;
    return 0;
}

    static void
ag_send_frame(void)
{
    char line[AG_BUF];
    char plain[AG_BUF];
    char msg[AG_BUF + 64];
    VTermPos cur;
    int r;
    int n;

    if (ag_sock == INVALID_SOCKET || ag_screen == NULL)
        return;
    n = snprintf(msg, sizeof msg, "BEGINFRAME %d %d\n", ag_rows, ag_cols);
    if (ag_send(msg, n) < 0)
        return;
    for (r = 0; r < ag_rows; ++r)
    {
        row_payload(ag_screen, r, ag_cols, line, sizeof line, plain, sizeof plain);
        n = snprintf(msg, sizeof msg, "ROW %d %s\n", r, line);
        if (ag_send(msg, n) < 0)
            return;
        n = snprintf(msg, sizeof msg, "TEXT %d %s\n", r, plain);
        if (ag_send(msg, n) < 0)
            return;
    }
    vterm_state_get_cursorpos(vterm_obtain_state(ag_vt), &cur);
    n = snprintf(msg, sizeof msg, "CURSOR %d %d %d\nENDFRAME\n", cur.row, cur.col,
            vterm_state_get_cursorvisible(vterm_obtain_state(ag_vt)) ? 1 : 0);
    if (ag_send(msg, n) < 0)
        return;
    ag_dirty = 0;
}

    static void
ag_resize(int rows, int cols)
{
    COORD sz;

    if (rows < 1)
        rows = 1;
    if (cols < 1)
        cols = 1;
    ag_rows = rows;
    ag_cols = cols;
    if (ag_vt != NULL)
        vterm_set_size(ag_vt, rows, cols);
    if (ag_hpc != NULL && pResizePseudoConsole != NULL)
    {
        sz.X = (SHORT)cols;
        sz.Y = (SHORT)rows;
        pResizePseudoConsole(ag_hpc, sz);
    }
    ag_dirty = 1;
}

    static void
ag_handle_line(char *line)
{
    if (strncmp(line, "RESIZE ", 7) == 0)
    {
        int rows = 0, cols = 0;

        if (sscanf(line + 7, "%d %d", &rows, &cols) == 2)
            ag_resize(rows, cols);
    }
    else if (strncmp(line, "KEY ", 4) == 0)
    {
        int n = atoi(line + 4);

        if (n < 0)
            n = 0;
        if (n > AG_BUF)
            n = AG_BUF;
        ag_key_need = n;
        ag_key_got = 0;
        if (n == 0)
            ag_key_need = 0;
    }
    else if (strcmp(line, "STOP") == 0)
    {
        if (ag_proc != NULL)
            TerminateProcess(ag_proc, 1);
    }
}

    static void
agent_win(void)
{
    const char *rows_s = getenv("AVIM_AGENT_ROWS");
    const char *cols_s = getenv("AVIM_AGENT_COLS");
    char inbuf[AG_BUF];
    char line[AG_BUF];
    int line_len = 0;
    int status = 1;

    if (rows_s != NULL)
        ag_rows = atoi(rows_s);
    if (cols_s != NULL)
        ag_cols = atoi(cols_s);
    if (ag_rows < 1)
        ag_rows = 1;
    if (ag_cols < 1)
        ag_cols = 1;

    if (ag_connect() != 0)
        exit(127);
    if (ag_open_conpty(ag_rows, ag_cols) != 0)
        exit(127);

    ag_vt = vterm_new(ag_rows, ag_cols);
    if (ag_vt == NULL)
        exit(127);
    vterm_set_utf8(ag_vt, 1);
    vterm_output_set_callback(ag_vt, ag_reply, NULL);
    ag_screen = vterm_obtain_screen(ag_vt);
    vterm_screen_enable_altscreen(ag_screen, 1);
    {
        VTermColor fg, bg;

        vterm_color_rgb(&fg, 240, 240, 240);
        vterm_color_rgb(&bg, 0x16, 0x18, 0x1d);
        vterm_screen_set_default_colors(ag_screen, &fg, &bg);
    }
    vterm_screen_reset(ag_screen, 1);

    while (ag_proc != NULL)
    {
        DWORD avail = 0;
        DWORD n = 0;
        DWORD code = 1;
        int i;

        if (WaitForSingleObject(ag_proc, 0) == WAIT_OBJECT_0)
        {
            if (GetExitCodeProcess(ag_proc, &code))
                status = (int)code;
            break;
        }
        if (ag_out != NULL)
        {
            for (;;)
            {
                avail = 0;
                if (!PeekNamedPipe(ag_out, NULL, 0, NULL, &avail, NULL)
                        || avail == 0)
                    break;
                if (avail > sizeof inbuf)
                    avail = sizeof inbuf;
                if (!ReadFile(ag_out, inbuf, avail, &n, NULL) || n == 0)
                    break;
                vterm_input_write(ag_vt, inbuf, (size_t)n);
                ag_dirty = 1;
            }
        }
        {
            int sock_closed = 0;

            for (;;)
            {
                int got = recv(ag_sock, inbuf, sizeof inbuf, 0);

                if (got == 0)
                {
                    sock_closed = 1;
                    break;
                }
                if (got < 0)
                {
                    if (WSAGetLastError() == WSAEWOULDBLOCK)
                        break;
                    sock_closed = 1;
                    break;
                }
                for (i = 0; i < got; ++i)
                {
                    if (ag_key_need > 0)
                    {
                        DWORD wrote = 0;

                        ag_key_buf[ag_key_got++] = inbuf[i];
                        if (ag_key_got >= ag_key_need)
                        {
                            if (ag_in != NULL)
                                WriteFile(ag_in, ag_key_buf, (DWORD)ag_key_need,
                                        &wrote, NULL);
                            ag_key_need = 0;
                            ag_key_got = 0;
                        }
                        continue;
                    }
                    if (inbuf[i] == '\n')
                    {
                        line[line_len] = '\0';
                        ag_handle_line(line);
                        line_len = 0;
                    }
                    else if (line_len + 1 < (int)sizeof line)
                        line[line_len++] = inbuf[i];
                }
            }
            if (sock_closed)
                break;
        }
        /* Same quiet-period publish as the Unix helper. */
        if (ag_dirty && !vterm_screen_sync_active(ag_screen))
        {
            DWORD began = GetTickCount();
            int ready = 0;

            while (!ready)
            {
                DWORD avail = 0;
                DWORD elapsed = GetTickCount() - began;
                u_long pending = 0;

                if (ag_out != NULL
                        && PeekNamedPipe(ag_out, NULL, 0, NULL, &avail, NULL)
                        && avail > 0)
                {
                    DWORD n = 0;

                    if (avail > sizeof inbuf)
                        avail = sizeof inbuf;
                    if (!ReadFile(ag_out, inbuf, avail, &n, NULL) || n == 0)
                        break;
                    vterm_input_write(ag_vt, inbuf, (size_t)n);
                    ag_dirty = 1;
                    if (elapsed < 16)
                        continue;
                }
                if (ioctlsocket(ag_sock, FIONREAD, &pending) == 0 && pending > 0)
                    break;
                if (avail == 0)
                {
                    Sleep(2);
                    elapsed = GetTickCount() - began;
                    if (ag_out == NULL
                            || !PeekNamedPipe(ag_out, NULL, 0, NULL, &avail, NULL)
                            || avail == 0)
                        ready = 1;
                }
                if (elapsed >= 16)
                    ready = 1;
            }
            if (ready && !vterm_screen_sync_active(ag_screen))
                ag_send_frame();
        }
        else
            Sleep(2);
    }

    {
        char msg[64];
        int n = snprintf(msg, sizeof msg, "EXIT %d\n", status);

        ag_send(msg, n);
    }
    if (ag_vt != NULL)
        vterm_free(ag_vt);
    if (ag_hpc != NULL && pClosePseudoConsole != NULL)
        pClosePseudoConsole(ag_hpc);
    if (ag_in != NULL)
        CloseHandle(ag_in);
    if (ag_out != NULL)
        CloseHandle(ag_out);
    if (ag_proc != NULL)
        CloseHandle(ag_proc);
    if (ag_sock != INVALID_SOCKET)
        closesocket(ag_sock);
    exit(status);
}

#endif

    void
avimagent_run(int argc, char **argv)
{
    (void)argc;
    (void)argv;

    /* The helper starts before option defaults are installed.  libvterm asks
     * utf_char2cells() for the width of every non-ASCII character, and that
     * reads 'ambiwidth' and 'emoji'.  A NULL 'ambiwidth' crashes on the first
     * box-drawing character a harness prints. */
    if (p_ambw == NULL)
        p_ambw = (char_u *)"single";
    if (p_emoji == NULL)
        p_emoji = (char_u *)TRUE;

#ifndef _WIN32
    agent_unix();
#else
    agent_win();
#endif
}
