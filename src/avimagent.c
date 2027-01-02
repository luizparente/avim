/* vi:set ts=4 sw=4 et:
 *
 * aVim Agent helper.
 *
 * The compositor starts this process.  It runs the harness on a pty, parses
 * the output with libvterm, and sends the rows that changed to the
 * compositor.  Keys and resize come back on the same socket.  The editor
 * never reads this pty.
 *
 * Only what is on the screen is ever sent, so the length of the thread does
 * not matter.  Lines that scroll off the top are kept here.
 *
 * Everything that is not about processes, ptys and sockets is shared by all
 * systems.
 */

#ifndef _WIN32
# define _GNU_SOURCE
#endif

#include "vim.h"
#include "avimagent.h"

#ifdef FEAT_TERMINAL
# include "libvterm/include/vterm.h"
#endif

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
# include <netinet/tcp.h>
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

/*
 * Cells and rows {{{1
 *
 * A row is sent as text.  \001 starts a color: six hex digits for the text,
 * six for the background and two for the attributes.  A character is one cell
 * wide, unless it is between \002 (one cell, several characters) or \003 (two
 * cells) and \004.  Blank cells at the end of the row are left out.
 */
#define ROW_COLOR   '\001'
#define ROW_CLUSTER '\002'
#define ROW_WIDE    '\003'
#define ROW_END	    '\004'

    void
avim_cell_blank(avim_cell_T *cell)
{
    memset(cell, 0, sizeof *cell);
    cell->text[0] = ' ';
    cell->len = 1;
    cell->width = 1;
    cell->fg = AVIM_CELL_FG;
    cell->bg = AVIM_CELL_BG;
}

    static int
cell_is_blank(const avim_cell_T *cell)
{
    return cell->len == 1 && cell->text[0] == ' ' && cell->bg == AVIM_CELL_BG
        && (cell->attr & (AVIM_ATTR_UNDERLINE | AVIM_ATTR_STRIKE)) == 0;
}

    static int
hex_value(const char *s, int n, unsigned int *val)
{
    unsigned int v = 0;
    int i;

    for (i = 0; i < n; ++i)
    {
        int c = s[i];

        if (c >= '0' && c <= '9')
            v = v * 16 + (unsigned int)(c - '0');
        else if (c >= 'a' && c <= 'f')
            v = v * 16 + (unsigned int)(c - 'a' + 10);
        else
            return 0;
    }
    *val = v;
    return 1;
}

/* The number of bytes of the UTF-8 character at "s", never past the NUL. */
    static int
utf8_len(const char *s)
{
    unsigned char c = (unsigned char)*s;
    int n = c >= 0xf0 ? 4 : c >= 0xe0 ? 3 : c >= 0xc0 ? 2 : 1;
    int i;

    for (i = 1; i < n; ++i)
        if (((unsigned char)s[i] & 0xc0) != 0x80)
            return i;
    return n;
}

/*
 * Put the row "s" in "cells", which has "cols" cells.  Every cell is set.
 */
    void
avim_row_decode(const char *s, avim_cell_T *cells, int cols)
{
    unsigned int fg = AVIM_CELL_FG, bg = AVIM_CELL_BG, attr = 0;
    int col = 0;

    while (*s != '\0' && col < cols)
    {
        int width = 1;
        int len;
        avim_cell_T *cell = cells + col;

        if (*s == ROW_COLOR)
        {
            if (!hex_value(s + 1, 6, &fg) || !hex_value(s + 7, 6, &bg)
                    || !hex_value(s + 13, 2, &attr))
                break;
            s += 15;
            continue;
        }
        if (*s == ROW_CLUSTER || *s == ROW_WIDE)
        {
            const char *end = strchr(s, ROW_END);

            if (end == NULL)
                break;
            width = *s == ROW_WIDE ? 2 : 1;
            ++s;
            len = (int)(end - s);
        }
        else
            len = utf8_len(s);
        avim_cell_blank(cell);
        cell->fg = fg;
        cell->bg = bg;
        cell->attr = (unsigned char)attr;
        if (width == 2 && col + 1 >= cols)
        {
            /* no room for the second half */
            width = 1;
        }
        else if (len > 0 && len <= AVIM_CELL_TEXT)
        {
            memcpy(cell->text, s, (size_t)len);
            cell->len = (unsigned char)len;
        }
        cell->width = (unsigned char)width;
        if (width == 2)
        {
            cell[1] = cell[0];
            memset(cell[1].text, 0, sizeof cell[1].text);
            cell[1].len = 0;
            cell[1].width = 0;
        }
        s += len;
        if (*s == ROW_END)
            ++s;
        col += width;
    }
    for (; col < cols; ++col)
        avim_cell_blank(cells + col);
}

#ifdef FEAT_TERMINAL
/* The most bytes one cell can take in a row. */
#define ROW_CELL_MAX (15 + AVIM_CELL_TEXT + 2)

/*
 * The opposite of avim_row_decode(), in allocated memory.  NULL when out of
 * memory.
 */
    static char *
row_encode(const avim_cell_T *cells, int cols)
{
    unsigned int fg = AVIM_CELL_FG, bg = AVIM_CELL_BG;
    int attr = 0;
    static char *out = NULL;
    static size_t out_size = 0;
    size_t n = 0, need;
    char *line;
    int col;

    while (cols > 0 && cell_is_blank(cells + cols - 1))
        --cols;
    need = (size_t)cols * ROW_CELL_MAX + 1;
    if (need > out_size)
    {
        char *grown = realloc(out, need);

        if (grown == NULL)
            return NULL;
        out = grown;
        out_size = need;
    }
    for (col = 0; col < cols; ++col)
    {
        const avim_cell_T *cell = cells + col;

        if (cell->width == 0)
            continue;
        if (cell->fg != fg || cell->bg != bg || cell->attr != attr)
        {
            fg = cell->fg;
            bg = cell->bg;
            attr = cell->attr;
            n += (size_t)sprintf(out + n, "%c%06x%06x%02x", ROW_COLOR,
                    fg & 0xffffff, bg & 0xffffff, attr & 0xff);
        }
        if (cell->width == 2)
            out[n++] = ROW_WIDE;
        else if (cell->len > 1)
            out[n++] = ROW_CLUSTER;
        memcpy(out + n, cell->text, cell->len);
        n += cell->len;
        if (cell->width == 2 || cell->len > 1)
            out[n++] = ROW_END;
    }
    out[n++] = '\0';
    line = malloc(n);
    if (line != NULL)
        memcpy(line, out, n);
    return line;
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

/* Halfway between two colors: faint text on its background. */
    static unsigned int
blend(unsigned int a, unsigned int b)
{
    return (((a >> 16 & 0xff) + (b >> 16 & 0xff)) / 2) << 16
        | (((a >> 8 & 0xff) + (b >> 8 & 0xff)) / 2) << 8
        | ((a & 0xff) + (b & 0xff)) / 2;
}

/* Turn a cell of the emulator into the cell that is sent. */
    static void
cell_from_vterm(const VTermScreen *screen, const VTermScreenCell *from,
        avim_cell_T *cell)
{
    VTermColor fg = from->fg;
    VTermColor bg = from->bg;
    int i, wide, n = 0;

    avim_cell_blank(cell);
    vterm_screen_convert_color_to_rgb(screen, &fg);
    vterm_screen_convert_color_to_rgb(screen, &bg);
    cell->fg = (unsigned int)fg.red << 16 | (unsigned int)fg.green << 8
        | fg.blue;
    cell->bg = (unsigned int)bg.red << 16 | (unsigned int)bg.green << 8
        | bg.blue;
    if (from->attrs.reverse)
    {
        unsigned int swap = cell->fg;

        cell->fg = cell->bg;
        cell->bg = swap;
    }
    if (from->attrs.dim)
        cell->fg = blend(cell->fg, cell->bg);
    if (from->attrs.conceal)
        cell->fg = cell->bg;
    if (from->attrs.bold)
        cell->attr |= AVIM_ATTR_BOLD;
    if (from->attrs.italic)
        cell->attr |= AVIM_ATTR_ITALIC;
    if (from->attrs.underline)
        cell->attr |= AVIM_ATTR_UNDERLINE;
    if (from->attrs.strike)
        cell->attr |= AVIM_ATTR_STRIKE;
    for (i = 0; i < VTERM_MAX_CHARS_PER_CELL && from->chars[i] != 0; ++i)
    {
        unsigned int c = from->chars[i];

        /* A control character would break the row, and (unsigned)-1 is the
         * second half of a wide character that was overwritten. */
        if (c < 0x20 || (c >= 0x7f && c < 0xa0) || c > 0x10ffff)
            break;
        /* Does not show, and terminals do not agree about what it does. */
        if (c >= 0x100 && !utf_printable((int)c))
            continue;
        n += utf32_utf8(c, cell->text + n);
    }
    /* When half of a wide character is overwritten nothing is left of it.
     * The emulator goes by the cell after it, which still has the other half
     * or no longer has it. */
    wide = from->chars[0] >= 0x1100 && from->chars[0] <= 0x10ffff
        && utf_uint2cells(from->chars[0]) == 2;
    if (wide && from->width != 2)
        n = 0;
    if (n > 0)
        cell->len = (unsigned char)n;
    else
        cell->text[0] = ' ';
    cell->width = wide && from->width == 2 ? 2 : 1;
}

/* Fill "cells" from "cols" cells of the emulator. */
    static void
row_from_vterm(const VTermScreen *screen, const VTermScreenCell *from,
        avim_cell_T *cells, int cols)
{
    int col = 0;

    while (col < cols)
    {
        /* Most of a row can be empty. */
        if (col > 0 && from[col].chars[0] == 0
                && memcmp(from + col, from + col - 1, sizeof *from) == 0)
        {
            cells[col] = cells[col - 1];
            ++col;
            continue;
        }
        cell_from_vterm(screen, from + col, cells + col);
        if (cells[col].width == 2)
        {
            if (col + 1 >= cols)
                cells[col].width = 1;
            else
            {
                cells[col + 1] = cells[col];
                memset(cells[col + 1].text, 0, sizeof cells[col + 1].text);
                cells[col + 1].len = 0;
                cells[col + 1].width = 0;
                ++col;
            }
        }
        ++col;
    }
}

#endif /* FEAT_TERMINAL */

/*
 * Keys {{{1
 *
 * The terminal that aVim runs in is set up by the editor.  It may report keys
 * in a way that the harness did not ask for.
 */

/*
 * Find the next key, mouse event or other sequence in "p".  Returns the
 * number of bytes and sets "type".  Returns 0 when more bytes are needed.
 */
    int
avim_key_token(const unsigned char *p, int n, int *type)
{
    int i;

    if (n <= 0)
        return 0;
    if (p[0] >= 0x20 && p[0] != 0x7f)
    {
        for (i = 1; i < n && p[i] >= 0x20 && p[i] != 0x7f; ++i)
            ;
        *type = AVIM_TOK_TEXT;
        return i;
    }
    if (p[0] != 0x1b)
    {
        *type = AVIM_TOK_CTRL;
        return 1;
    }
    if (n < 2)
        return 0;
    if (p[1] == 0x1b)
    {
        *type = AVIM_TOK_ESC;
        return 1;
    }
    if (p[1] == ']' || p[1] == 'P' || p[1] == '_' || p[1] == '^')
    {
        /* An answer that ends in BEL or ESC \. */
        for (i = 2; i < n; ++i)
        {
            if (p[i] == 0x07 && p[1] == ']')
            {
                *type = AVIM_TOK_REPLY;
                return i + 1;
            }
            if (p[i] == 0x1b)
            {
                if (i + 1 >= n)
                    return 0;
                if (p[i + 1] == '\\')
                {
                    *type = AVIM_TOK_REPLY;
                    return i + 2;
                }
                /* Not an answer: Alt and this key. */
                *type = AVIM_TOK_KEY;
                return 2;
            }
        }
        return 0;
    }
    if (p[1] == 'O')
    {
        if (n < 3)
            return 0;
        *type = AVIM_TOK_KEY;
        return p[2] >= 0x20 && p[2] < 0x7f ? 3 : 2;
    }
    if (p[1] != '[')
    {
        /* Alt and a key, which can be more than one byte. */
        for (i = 2; i < n && i < 5 && p[1] >= 0xc0 && (p[i] & 0xc0) == 0x80;
                ++i)
            ;
        *type = AVIM_TOK_KEY;
        return i;
    }
    if (n < 3)
        return 0;
    if (p[2] == 'M')
    {
        *type = AVIM_TOK_MOUSE;
        return n < 6 ? 0 : 6;
    }
    for (i = 2; i < n && p[i] >= 0x20 && p[i] < 0x40; ++i)
        ;
    if (i >= n)
        return 0;
    if (p[i] < 0x40 || p[i] > 0x7e)
    {
        /* Not a sequence after all. */
        *type = AVIM_TOK_KEY;
        return 2;
    }
    *type = AVIM_TOK_KEY;
    if (p[2] == '<' && (p[i] == 'M' || p[i] == 'm'))
        *type = AVIM_TOK_MOUSE;
    else if (p[2] == '?' || p[2] == '>' || p[2] == '=' || p[i] == 't'
            || p[i] == 'n' || p[i] == 'c' || p[i] == 'y')
        *type = AVIM_TOK_REPLY;
    else if (p[i] == 'M' && i > 2)
        *type = AVIM_TOK_MOUSE;
    else if ((p[i] == 'I' || p[i] == 'O') && i == 2)
        *type = AVIM_TOK_FOCUS;
    else if (p[i] == '~' && i == 5
            && (memcmp(p + 2, "200", 3) == 0 || memcmp(p + 2, "201", 3) == 0))
        *type = AVIM_TOK_PASTE;
    else if (p[i] == 'R' && i > 2)
    {
        int row = 0, col = 0;

        /* F3 with a modifier looks like a cursor position in the first
         * row. */
        if (sscanf((const char *)p + 2, "%d;%d", &row, &col) == 2
                && (row != 1 || col < 2 || col > 16))
            *type = AVIM_TOK_REPLY;
    }
    return i + 1;
}

#define KEY_SHIFT   1
#define KEY_ALT	    2
#define KEY_CTRL    4

/*
 * Get the character and the modifiers from a key that the terminal reports
 * as "CSI code ; mod u" or "CSI 27 ; mod ; code ~", or that is a control
 * character.  Returns 0 for any other key, -1 when the key is released.
 */
    int
avim_key_decode(const unsigned char *p, int n, int *code, int *mod)
{
    char buf[64];
    int c = 0, m = 1, event = 1;
    char *s;

    if (n == 1 && p[0] < 0x20)
    {
        if (p[0] == 0x1b || p[0] == '\r' || p[0] == '\t')
        {
            *code = p[0];
            *mod = 0;
        }
        else
        {
            *code = p[0] + 0x40;
            if (*code >= 'A' && *code <= 'Z')
                *code += 'a' - 'A';
            *mod = KEY_CTRL;
        }
        return 1;
    }
    if (n < 4 || n >= (int)sizeof buf || p[0] != 0x1b || p[1] != '[')
        return 0;
    memcpy(buf, p + 2, (size_t)(n - 2));
    buf[n - 2] = '\0';
    if (p[n - 1] == 'u')
    {
        c = (int)strtol(buf, &s, 10);
        if (s == buf)
            return 0;
        /* "code:shifted:base" */
        while (*s == ':' || (*s >= '0' && *s <= '9'))
            ++s;
    }
    else if (p[n - 1] == '~' && strncmp(buf, "27;", 3) == 0)
    {
        char *t = strchr(buf + 3, ';');

        if (t == NULL)
            return 0;
        c = atoi(t + 1);
        s = buf + 2;
    }
    else
        return 0;
    if (*s == ';')
    {
        m = (int)strtol(s + 1, &s, 10);
        if (*s == ':')
            event = atoi(s + 1);
    }
    if (c <= 0)
        return 0;
    m = m > 0 ? (m - 1) & 7 : 0;
    /* xterm reports CTRL-] as code 29 or as code 93, depending on how it is
     * set up. */
    if (c < 0x20 && c != 0x1b && c != '\r' && c != '\t' && c != '\b')
    {
        c += 0x40;
        m |= KEY_CTRL;
    }
    if ((m & KEY_CTRL) != 0 && c >= 'A' && c <= 'Z')
        c += 'a' - 'A';
    *code = c;
    *mod = m;
    return event == 3 ? -1 : 1;
}

#ifdef FEAT_TERMINAL
/*
 * The emulator {{{1
 */
static VTerm *ag_vt = NULL;
static VTermScreen *ag_screen = NULL;
static int ag_rows = 24;
static int ag_cols = 80;
static int ag_is_shell = 0;
static int ag_altscreen = 0;

/* Bytes that wait for the other side to take them.  Nothing blocks on the
 * harness or on the compositor: each could be waiting for this process. */
typedef struct
{
    char    *buf;
    size_t  len;
    size_t  off;
    size_t  size;
} ag_queue_T;

static ag_queue_T ag_to_pty;
static ag_queue_T ag_to_comp;

    static int
queue_add(ag_queue_T *q, const char *s, size_t n)
{
    if (q->off > 0 && (q->off == q->len || q->len + n > q->size))
    {
        memmove(q->buf, q->buf + q->off, q->len - q->off);
        q->len -= q->off;
        q->off = 0;
    }
    if (q->len + n > q->size)
    {
        size_t size = q->size < 4096 ? 4096 : q->size;
        char *grown;

        while (size < q->len + n)
            size *= 2;
        grown = realloc(q->buf, size);
        if (grown == NULL)
            return 0;
        q->buf = grown;
        q->size = size;
    }
    memcpy(q->buf + q->len, s, n);
    q->len += n;
    return 1;
}

    static int
queue_empty(const ag_queue_T *q)
{
    return q->off >= q->len;
}

/* What the emulator answers and the keys it encodes go to the harness. */
    static void
ag_reply(const char *s, size_t len, void *user UNUSED)
{
    (void)queue_add(&ag_to_pty, s, len);
}

/*
 * Lines that scrolled off the top, the newest last.  Each is an encoded row.
 */
#define SB_LINES 10000

static char *sb_line[SB_LINES];
static int sb_first = 0;
static int sb_count = 0;
/* How many lines the panel is scrolled back. */
static int ag_view = 0;

    static char **
sb_get(int idx)
{
    return &sb_line[(sb_first + idx) % SB_LINES];
}

static avim_cell_T *ag_cells = NULL;	    /* work space for one row */
static int ag_cells_size = 0;

    static avim_cell_T *
ag_cell_space(int cols)
{
    if (cols > ag_cells_size)
    {
        avim_cell_T *grown = realloc(ag_cells,
                (size_t)cols * sizeof(avim_cell_T));

        if (grown == NULL)
            return NULL;
        ag_cells = grown;
        ag_cells_size = cols;
    }
    return ag_cells;
}

/* The screen is also shown on another device, see "Remote" below.  Nothing of
 * this is used while there is no server. */
static int rm_sock = -1;	/* the server, -1 when there is none */
static int rm_sized = 0;	/* the other device chose the size */
static int rm_base = 0;		/* the number of the first line in sb_line[] */
static int rm_low = 0;		/* the lines before this one did not change */
static int rm_dirty = 0;	/* something was written since the last frame */
static long rm_since = 0;	/* the first of it */

/*
 * The rows of the emulator, encoded, and the rows the compositor has.
 * "row_new" is set for a row that has to be encoded again.
 */
static char **row_enc = NULL;
static char **row_sent = NULL;
static char *row_new = NULL;
static int row_alloc = 0;
static int ag_sent_cursor[3] = { -1, -1, -1 };
static int ag_sent_size[2] = { 0, 0 };

    static void
rows_all_new(void)
{
    if (row_new != NULL)
        memset(row_new, 1, (size_t)row_alloc);
}

    static int
rows_alloc(int rows)
{
    char **enc, **sent;
    char *fresh;
    int i;

    if (rows > row_alloc)
    {
        enc = calloc((size_t)rows, sizeof(char *));
        sent = calloc((size_t)rows, sizeof(char *));
        fresh = calloc((size_t)rows, 1);
        if (enc == NULL || sent == NULL || fresh == NULL)
        {
            free(enc);
            free(sent);
            free(fresh);
            return 0;
        }
        for (i = 0; i < row_alloc; ++i)
        {
            enc[i] = row_enc[i];
            sent[i] = row_sent[i];
        }
        free(row_enc);
        free(row_sent);
        free(row_new);
        row_enc = enc;
        row_sent = sent;
        row_new = fresh;
        row_alloc = rows;
    }
    rows_all_new();
    return 1;
}

    static int
ag_damage(VTermRect rect, void *user UNUSED)
{
    int row;

    for (row = rect.start_row; row < rect.end_row && row < row_alloc; ++row)
        if (row >= 0)
            row_new[row] = 1;
    return 1;
}

    static int
ag_settermprop(VTermProp prop, VTermValue *val, void *user UNUSED)
{
    if (prop == VTERM_PROP_ALTSCREEN)
    {
        ag_altscreen = val->boolean;
        ag_view = 0;
        rows_all_new();
    }
    return 1;
}

    static int
ag_bell(void *user UNUSED)
{
    (void)queue_add(&ag_to_comp, "BELL\n", 5);
    return 1;
}

    static int
ag_pushline(int cols, const VTermScreenCell *cells, void *user UNUSED)
{
    avim_cell_T *work = ag_cell_space(cols);
    char *line;

    if (work == NULL)
        return 0;
    /* The blanks at the end are not stored, do not convert all of them. */
    if (cols > 0 && cells[cols - 1].chars[0] == 0)
    {
        cell_from_vterm(ag_screen, cells + cols - 1, work);
        if (cell_is_blank(work))
            while (cols > 1 && cells[cols - 2].chars[0] == 0
                    && memcmp(cells + cols - 1, cells + cols - 2,
                                                        sizeof *cells) == 0)
                --cols;
    }
    row_from_vterm(ag_screen, cells, work, cols);
    line = row_encode(work, cols);
    if (line == NULL)
        return 0;
    if (sb_count == SB_LINES)
    {
        free(sb_line[sb_first]);
        sb_line[sb_first] = NULL;
        sb_first = (sb_first + 1) % SB_LINES;
        --sb_count;
        ++rm_base;
    }
    *sb_get(sb_count++) = line;
    /* A panel that is scrolled back keeps showing the same lines. */
    if (ag_view > 0 && ag_view < sb_count)
        ++ag_view;
    return 1;
}

/* A panel that gets taller takes lines back, like other terminals. */
    static int
ag_popline(int cols, VTermScreenCell *cells, void *user UNUSED)
{
    avim_cell_T *work = ag_cell_space(cols);
    char **line;
    int col;

    if (work == NULL || sb_count == 0)
        return 0;
    line = sb_get(--sb_count);
    avim_row_decode(*line, work, cols);
    free(*line);
    *line = NULL;
    if (rm_low > rm_base + sb_count)
        rm_low = rm_base + sb_count;
    if (ag_view > 0)
        --ag_view;
    for (col = 0; col < cols; ++col)
    {
        const avim_cell_T *from = work + col;
        VTermScreenCell *to = cells + col;
        const char *s = from->text;
        int left = from->len;
        int i = 0;

        memset(to, 0, sizeof *to);
        to->width = from->width == 2 ? 2 : 1;
        while (left > 0 && i < VTERM_MAX_CHARS_PER_CELL)
        {
            char ch[8];
            int n;

            memset(ch, 0, sizeof ch);
            memcpy(ch, s, (size_t)(left < 4 ? left : 4));
            n = utf8_len(ch);
            to->chars[i++] = (uint32_t)utf_ptr2char((char_u *)ch);
            s += n;
            left -= n;
        }
        if (cell_is_blank(from))
            to->chars[0] = 0;
        to->attrs.bold = (from->attr & AVIM_ATTR_BOLD) != 0;
        to->attrs.italic = (from->attr & AVIM_ATTR_ITALIC) != 0;
        to->attrs.underline = (from->attr & AVIM_ATTR_UNDERLINE) != 0;
        to->attrs.strike = (from->attr & AVIM_ATTR_STRIKE) != 0;
        vterm_color_rgb(&to->fg, (uint8_t)(from->fg >> 16),
                (uint8_t)(from->fg >> 8), (uint8_t)from->fg);
        vterm_color_rgb(&to->bg, (uint8_t)(from->bg >> 16),
                (uint8_t)(from->bg >> 8), (uint8_t)from->bg);
    }
    return 1;
}

    static int
ag_sb_clear(void *user UNUSED)
{
    while (sb_count > 0)
    {
        char **line = sb_get(--sb_count);

        free(*line);
        *line = NULL;
    }
    sb_first = 0;
    rm_base = rm_low = 0;
    ag_view = 0;
    return 1;
}

static VTermScreenCallbacks ag_callbacks = {
    ag_damage,		/* damage */
    NULL,		/* moverect: the rows are damaged instead */
    NULL,		/* movecursor */
    ag_settermprop,	/* settermprop */
    ag_bell,		/* bell */
    NULL,		/* resize */
    ag_pushline,	/* sb_pushline */
    ag_popline,		/* sb_popline */
    ag_sb_clear,	/* sb_clear */
    NULL		/* sb_pushline4 */
};

    static int
ag_start_vterm(void)
{
    VTermColor fg, bg;

    ag_vt = vterm_new(ag_rows, ag_cols);
    if (ag_vt == NULL || !rows_alloc(ag_rows))
        return 0;
    vterm_set_utf8(ag_vt, 1);
    vterm_output_set_callback(ag_vt, ag_reply, NULL);
    ag_screen = vterm_obtain_screen(ag_vt);
    vterm_screen_set_callbacks(ag_screen, &ag_callbacks, NULL);
    vterm_screen_enable_altscreen(ag_screen, 1);
    vterm_color_rgb(&fg, AVIM_CELL_FG >> 16, AVIM_CELL_FG >> 8 & 0xff,
            AVIM_CELL_FG & 0xff);
    vterm_color_rgb(&bg, AVIM_CELL_BG >> 16, AVIM_CELL_BG >> 8 & 0xff,
            AVIM_CELL_BG & 0xff);
    vterm_screen_set_default_colors(ag_screen, &fg, &bg);
    vterm_screen_reset(ag_screen, 1);
    return 1;
}

/*
 * Frames {{{1
 */
/* Something was written since the last frame. */
static int ag_dirty = 1;
static long ag_dirty_since = 0;	    /* the first write */
static long ag_dirty_last = 0;	    /* the last write */

/* A frame is sent when the harness is quiet for this long, */
#define FRAME_QUIET 2
/* and at the latest after this time. */
#define FRAME_MAX   16
/* A synchronized update that takes longer is shown anyway. */
#define SYNC_MAX    500

static unsigned int ag_sync_seen = 0;
static long ag_sync_since = 0;

static long ag_now(void);

/* Milliseconds since "then".  The clock may have been set back. */
    static long
ag_since(long then)
{
    long ms = ag_now() - then;

    return ms < 0 ? FRAME_MAX + SYNC_MAX : ms;
}

    static void
ag_touch(void)
{
    long now = ag_now();

    if (!ag_dirty)
        ag_dirty_since = now;
    if (!rm_dirty)
        rm_since = now;
    rm_dirty = 1;
    ag_dirty = 1;
    ag_dirty_last = now;
}

/*
 * Whether the harness works.  There is no standard way for it to tell, so this
 * goes by what it writes: a spinner or text that keeps coming is work, and
 * silence is the end of it.  One short redraw is not work, and neither is the
 * answer to a key, a mouse event or a new size.  In milliseconds.
 */
#define BUSY_START  1000    /* output that goes on this long is work */
#define BUSY_GAP    1000    /* the longest pause in it before that */
#define BUSY_QUIET  3000    /* silence that ends it */
#define BUSY_ECHO   400	    /* output this soon after input is the answer */

static int ag_busy = 0;
static int ag_busy_sent = 0;
static int ag_busy_run = 0;	/* output is coming, it may become work */
static long ag_busy_from = 0;	/* when that began */
static long ag_busy_last = 0;	/* when the last of it came */
static int ag_input_seen = 0;
static long ag_input_last = 0;

    static void
ag_busy_input(void)
{
    ag_input_seen = 1;
    ag_input_last = ag_now();
}

    static void
ag_busy_output(void)
{
    if (ag_is_shell || (ag_input_seen && ag_since(ag_input_last) < BUSY_ECHO))
        return;
    if (!ag_busy && (!ag_busy_run || ag_since(ag_busy_last) >= BUSY_GAP))
    {
        ag_busy_run = 1;
        ag_busy_from = ag_now();
    }
    ag_busy_last = ag_now();
    if (ag_since(ag_busy_from) >= BUSY_START)
        ag_busy = 1;
}

/* Tell the compositor when it changed.  After ag_publish(), which holds back a
 * frame while there is something in the queue. */
    static void
ag_busy_tell(void)
{
    char msg[16];
    int n;

    if (ag_busy && ag_since(ag_busy_last) >= BUSY_QUIET)
        ag_busy = ag_busy_run = 0;
    if (ag_busy == ag_busy_sent)
        return;
    n = sprintf(msg, "BUSY %d\n", ag_busy);
    if (queue_add(&ag_to_comp, msg, (size_t)n))
        ag_busy_sent = ag_busy;
}

    static void
ag_output(const char *s, size_t n)
{
    (void)vterm_input_write(ag_vt, s, n);
    ag_touch();
    ag_busy_output();
}

/*
 * Encode the rows of the emulator that changed.  While a synchronized update
 * is open the emulator returns the last complete screen.
 */
    static void
rows_encode(void)
{
    VTermScreenCell *from = NULL;
    int row, col;

    for (row = 0; row < ag_rows && row < row_alloc; ++row)
    {
        avim_cell_T *work;
        char *line;

        if (!row_new[row])
            continue;
        if (from == NULL)
            from = malloc((size_t)ag_cols * sizeof *from);
        work = ag_cell_space(ag_cols);
        if (from == NULL || work == NULL)
            break;
        for (col = 0; col < ag_cols; ++col)
        {
            VTermPos pos;

            pos.row = row;
            pos.col = col;
            memset(from + col, 0, sizeof *from);
            (void)vterm_screen_get_cell(ag_screen, pos, from + col);
        }
        row_from_vterm(ag_screen, from, work, ag_cols);
        line = row_encode(work, ag_cols);
        if (line == NULL)
            break;
        free(row_enc[row]);
        row_enc[row] = line;
        row_new[row] = 0;
    }
    free(from);
}

/* A harness that redraws without a synchronized update takes the cursor all
 * over the screen.  When it goes to another row it may only be there to draw,
 * it is shown there when the harness is quiet for this long, */
#define CURSOR_QUIET 10
/* and at the latest after this time. */
#define CURSOR_MAX  200

static int ag_cursor_held = 0;	    /* the compositor has an older one */
static long ag_cursor_since = 0;    /* since when */

/*
 * Whether the compositor has to keep the cursor it has instead of "cursor".
 */
    static int
ag_hold_cursor(const int *cursor)
{
    const int *sent = ag_sent_cursor;
    long quiet = ag_since(ag_dirty_last);

    if (sent[2] < 0 || (!sent[2] && !cursor[2])
            || memcmp(cursor, sent, sizeof ag_sent_cursor) == 0
            || ag_sent_size[0] != ag_rows || ag_sent_size[1] != ag_cols
            || vterm_screen_sync_active(ag_screen)
            || quiet >= CURSOR_QUIET)
        return 0;
    /* What was typed moves it in the row, do not wait for that. */
    if (quiet >= FRAME_QUIET
            && (!sent[2] || (cursor[2] && cursor[0] == sent[0])))
        return 0;
    if (!ag_cursor_held)
        ag_cursor_since = ag_now();
    return ag_since(ag_cursor_since) < CURSOR_MAX;
}

/*
 * Send what changed since the last frame.  With "hold" the cursor may stay
 * where it was, see ag_hold_cursor().
 */
    static void
ag_send_frame(int hold)
{
    char msg[64];
    int cursor[3];
    VTermPos pos;
    int visible;
    int row, n;
    int resized = ag_sent_size[0] != ag_rows || ag_sent_size[1] != ag_cols;
    int begun = 0;

    ag_dirty = 0;
    rows_encode();
    if (!vterm_screen_sync_cursor(ag_screen, &pos, &visible))
    {
        vterm_state_get_cursorpos(vterm_obtain_state(ag_vt), &pos);
        visible = vterm_state_get_cursorvisible(vterm_obtain_state(ag_vt));
    }
    cursor[0] = pos.row + ag_view;
    cursor[1] = pos.col;
    cursor[2] = visible && cursor[0] < ag_rows;
    ag_cursor_held = hold && ag_hold_cursor(cursor);
    if (ag_cursor_held)
        memcpy(cursor, ag_sent_cursor, sizeof cursor);

    for (row = 0; row < ag_rows && row < row_alloc; ++row)
    {
        const char *line = row < ag_view ? *sb_get(sb_count - ag_view + row)
            : row_enc[row - ag_view];
        char *copy;

        if (line == NULL)
            line = "";
        if (!resized && row_sent[row] != NULL
                && strcmp(row_sent[row], line) == 0)
            continue;
        copy = malloc(strlen(line) + 1);
        if (copy == NULL)
            continue;
        strcpy(copy, line);
        free(row_sent[row]);
        row_sent[row] = copy;
        if (!begun)
        {
            n = sprintf(msg, "BEGINFRAME %d %d\n", ag_rows, ag_cols);
            (void)queue_add(&ag_to_comp, msg, (size_t)n);
            begun = 1;
        }
        n = sprintf(msg, "ROW %d ", row);
        (void)queue_add(&ag_to_comp, msg, (size_t)n);
        (void)queue_add(&ag_to_comp, line, strlen(line));
        (void)queue_add(&ag_to_comp, "\n", 1);
    }
    if (memcmp(cursor, ag_sent_cursor, sizeof cursor) != 0 || begun)
    {
        memcpy(ag_sent_cursor, cursor, sizeof cursor);
        n = sprintf(msg, "CURSOR %d %d %d\n%s", cursor[0], cursor[1],
                cursor[2], begun ? "ENDFRAME\n" : "");
        (void)queue_add(&ag_to_comp, msg, (size_t)n);
    }
    ag_sent_size[0] = ag_rows;
    ag_sent_size[1] = ag_cols;
}

/*
 * Send a frame when it is time to.  Returns the number of milliseconds until
 * this has to be called again, -1 when there is nothing to wait for.
 */
    static long
ag_publish(void)
{
    long wait = -1;

    if (vterm_screen_sync_active(ag_screen))
    {
        if (vterm_screen_sync_count(ag_screen) != ag_sync_seen)
        {
            ag_sync_seen = vterm_screen_sync_count(ag_screen);
            ag_sync_since = ag_now();
        }
        if (ag_since(ag_sync_since) >= SYNC_MAX)
        {
            /* The end never came.  Do not freeze the panel. */
            vterm_screen_sync_end(ag_screen);
            ag_touch();
        }
        else
            wait = SYNC_MAX - ag_since(ag_sync_since);
    }
    /* The panel keeps what it shows while the screen has the size of another
     * device, it gets all of it when it has its own size again. */
    if (rm_sized)
        return wait;
    /* The compositor is behind.  Send the newest screen when it is not. */
    if (!queue_empty(&ag_to_comp))
        return wait;
    if (!ag_dirty)
    {
        long left;

        if (!ag_cursor_held)
            return wait;
        left = CURSOR_QUIET - ag_since(ag_dirty_last);
        if (left > 0)
            return wait >= 0 && wait < left ? wait : left;
        ag_send_frame(1);
        return wait;
    }
    /* An open update means that the screen before it is complete.  Otherwise
     * wait for a pause, so that half a redraw is not shown. */
    if (vterm_screen_sync_active(ag_screen)
            || ag_since(ag_dirty_last) >= FRAME_QUIET
            || ag_since(ag_dirty_since) >= FRAME_MAX)
    {
        ag_send_frame(1);
        if (ag_cursor_held && (wait < 0 || wait > CURSOR_QUIET))
            wait = CURSOR_QUIET;
        return wait;
    }
    return FRAME_QUIET - ag_since(ag_dirty_last);
}

/* Scroll the panel back ("lines" is positive) or forward. */
    static void
ag_scroll(int lines)
{
    int view = ag_view + lines;

    if (view > sb_count)
        view = sb_count;
    if (view < 0)
        view = 0;
    if (view != ag_view)
    {
        ag_view = view;
        ag_touch();
    }
}

/* Take the new size.  Returns 0 when it is the size there is already: the
 * harness must not redraw for that. */
    static int
ag_set_size(int rows, int cols)
{
    if (rows < 1)
        rows = 1;
    if (cols < 1)
        cols = 1;
    if (rows == ag_rows && cols == ag_cols)
        return 0;
    if (!rows_alloc(rows))
        return 0;
    ag_view = 0;
    ag_rows = rows;
    ag_cols = cols;
    if (ag_vt != NULL)
    {
        vterm_set_size(ag_vt, rows, cols);
        vterm_get_size(ag_vt, &ag_rows, &ag_cols);
    }
    rows_all_new();
    ag_touch();
    return 1;
}

/*
 * Input {{{1
 */
/* Whether the harness asked for a report of keys with modifiers. */
    static int
ag_wants_mods(void)
{
    return vterm_is_modify_other_keys(ag_vt) || vterm_is_kitty_keyboard(ag_vt);
}

/*
 * Give the harness a key that the terminal reported with its modifiers.  A
 * harness that did not ask for that gets what a plain terminal sends.
 */
    static void
ag_mod_key(int code, int mod)
{
    char out[8];
    int n = 0;

    if (ag_wants_mods())
    {
        VTermKey key = code == '\r' ? VTERM_KEY_ENTER
            : code == '\t' ? VTERM_KEY_TAB
            : code == 0x1b ? VTERM_KEY_ESCAPE
            : code == 0x7f || code == '\b' ? VTERM_KEY_BACKSPACE
            : VTERM_KEY_NONE;

        if (key != VTERM_KEY_NONE)
            vterm_keyboard_key(ag_vt, key, (VTermModifier)mod);
        else
            vterm_keyboard_unichar(ag_vt, (uint32_t)code, (VTermModifier)mod);
        return;
    }
    if (code == '\t' && (mod & KEY_SHIFT) != 0)
    {
        ag_reply("\033[Z", 3, NULL);
        return;
    }
    /* Shift-Enter and CTRL-Enter are a line break in a harness, where Enter
     * sends the message.  ESC CR is how that is typed in a terminal that
     * cannot report them.  In a shell it would be another command. */
    if ((mod & KEY_ALT) != 0 || (code == '\r' && mod != 0 && !ag_is_shell))
        out[n++] = 0x1b;
    if (code == 0x7f && (mod & KEY_CTRL) != 0)
        code = '\b';
    else if ((mod & KEY_CTRL) != 0)
    {
        if (code == ' ' || code == '2')
            code = 0;
        else if (code == '/' || code == '7')
            code = 0x1f;
        else if (code == '?' || code == '8')
            code = 0x7f;
        else if (code >= '3' && code <= '6')
            code = code - '3' + 0x1b;
        else if (code >= '@' && code < 0x7f)
            code &= 0x1f;
    }
    else if ((mod & KEY_SHIFT) != 0 && code >= 'a' && code <= 'z')
        code -= 'a' - 'A';
    n += utf32_utf8((unsigned int)code, out + n);
    ag_reply(out, (size_t)n, NULL);
}

    static void
ag_mouse(const unsigned char *p, int n)
{
    char buf[48];
    int btn, col, row, button, wheel;
    int mod = 0;
    VTermMouseState state;

    if (n < 6 || n >= (int)sizeof buf || p[2] != '<')
        return;
    memcpy(buf, p, (size_t)n);
    buf[n] = '\0';
    if (sscanf(buf + 3, "%d;%d;%d", &btn, &col, &row) != 3)
        return;
    wheel = (btn & 0x40) != 0;
    vterm_state_get_mousestate(vterm_obtain_state(ag_vt), &state);
    if (state.flags == 0)
    {
        if (!wheel)
        {
#ifdef _WIN32
            /* ConPTY does not pass on that the program wants the mouse. */
            ag_reply((const char *)p, (size_t)n, NULL);
#endif
            return;
        }
        if ((btn & 3) > 1)
            return;
        if (ag_altscreen)
        {
            /* There is nothing to scroll back to.  Other terminals send
             * arrow keys. */
            int i;

            for (i = 0; i < 3; ++i)
                vterm_keyboard_key(ag_vt, (btn & 1) != 0 ? VTERM_KEY_DOWN
                        : VTERM_KEY_UP, VTERM_MOD_NONE);
        }
        else
            ag_scroll((btn & 1) != 0 ? -3 : 3);
        return;
    }
    if ((btn & 4) != 0)
        mod |= VTERM_MOD_SHIFT;
    if ((btn & 8) != 0)
        mod |= VTERM_MOD_ALT;
    if ((btn & 16) != 0)
        mod |= VTERM_MOD_CTRL;
    vterm_mouse_move(ag_vt, row - 1, col - 1, (VTermModifier)mod);
    if ((btn & 0x20) != 0)
        return;
    button = (btn & 3) + (wheel ? 4 : 1);
    if (wheel || button < 4)
        vterm_mouse_button(ag_vt, button, p[n - 1] == 'M',
                (VTermModifier)mod);
}

/*
 * Give the harness one key, mouse event or other token.
 */
    static void
ag_token(const unsigned char *p, int n, int type)
{
    int code, mod, got;

    if (type == AVIM_TOK_MOUSE)
    {
        ag_mouse(p, n);
        return;
    }
    if (type == AVIM_TOK_FOCUS)
    {
        /* These do nothing when the harness did not ask for them. */
        if (p[2] == 'I')
            vterm_state_focus_in(vterm_obtain_state(ag_vt));
        else
            vterm_state_focus_out(vterm_obtain_state(ag_vt));
        return;
    }
    if (type == AVIM_TOK_REPLY)
        return;
    if (type == AVIM_TOK_KEY && !ag_altscreen && n == 6
            && (memcmp(p, "\033[5;2~", 6) == 0
                || memcmp(p, "\033[6;2~", 6) == 0))
    {
        /* Shift-PageUp and Shift-PageDown */
        int page = ag_rows > 2 ? ag_rows - 1 : 1;

        ag_scroll(p[2] == '5' ? page : -page);
        return;
    }
    /* Typing shows the end again. */
    ag_scroll(-ag_view);
    if (type == AVIM_TOK_PASTE)
    {
        if (p[4] == '0')
            vterm_keyboard_start_paste(ag_vt);
        else
            vterm_keyboard_end_paste(ag_vt);
        return;
    }
    if (type == AVIM_TOK_ESC || (type == AVIM_TOK_CTRL && p[0] == 0x1b))
    {
        vterm_keyboard_key(ag_vt, VTERM_KEY_ESCAPE, VTERM_MOD_NONE);
        return;
    }
    if (type == AVIM_TOK_KEY)
    {
        if (n == 3 && (p[1] == '[' || p[1] == 'O')
                && vim_strchr((char_u *)"ABCDHF", p[2]) != NULL)
        {
            /* The harness chooses between CSI and SS3. */
            VTermKey key = p[2] == 'A' ? VTERM_KEY_UP
                : p[2] == 'B' ? VTERM_KEY_DOWN
                : p[2] == 'C' ? VTERM_KEY_RIGHT
                : p[2] == 'D' ? VTERM_KEY_LEFT
                : p[2] == 'H' ? VTERM_KEY_HOME : VTERM_KEY_END;

            vterm_keyboard_key(ag_vt, key, VTERM_MOD_NONE);
            return;
        }
        got = avim_key_decode(p, n, &code, &mod);
        if (got > 0)
            ag_mod_key(code, mod);
        if (got != 0)
            return;
    }
    ag_reply((const char *)p, (size_t)n, NULL);
}

/*
 * Keys from the compositor.  A paste is passed on as it is, up to the token
 * that ends it.
 */
static int ag_pasting = 0;

    static void
ag_keys(const unsigned char *p, int n)
{
    while (n > 0)
    {
        int type = AVIM_TOK_TEXT;
        int len;

        if (ag_pasting)
        {
            for (len = 0; len < n && p[len] != 0x1b; ++len)
                ;
            if (len == 0 && n >= 6 && memcmp(p, "\033[201~", 6) == 0)
            {
                len = 6;
                ag_pasting = 0;
                type = AVIM_TOK_PASTE;
            }
            else if (len == 0)
                len = 1;
            if (type == AVIM_TOK_PASTE)
                ag_token(p, len, type);
            else
                ag_reply((const char *)p, (size_t)len, NULL);
        }
        else
        {
            len = avim_key_token(p, n, &type);
            if (len <= 0)
            {
                /* The compositor gave up waiting for the rest. */
                len = n;
                type = n == 1 ? AVIM_TOK_ESC : AVIM_TOK_TEXT;
            }
            if (type == AVIM_TOK_PASTE && p[4] == '0')
                ag_pasting = 1;
            ag_token(p, len, type);
        }
        p += len;
        n -= len;
    }
}

static void ag_stop_child(void);
static void ag_resize_child(void);
#ifndef _WIN32
static int rm_local_line(const char *line);
#endif

    static void
ag_handle_line(char *line)
{
    int a = 0, b = 0;

#ifndef _WIN32
    if (rm_local_line(line))
        return;
#endif
    if (sscanf(line, "RESIZE %d %d", &a, &b) == 2)
    {
        if (ag_set_size(a, b))
        {
            ag_busy_input();
            ag_resize_child();
        }
    }
    else if (strcmp(line, "BOTTOM") == 0)
        ag_scroll(-ag_view);
    else if (strcmp(line, "STOP") == 0)
        ag_stop_child();
}

/* Bytes from the compositor: lines, and "KEY n" that n bytes follow. */
    static void
ag_feed(const char *buf, int n)
{
    static char line[256];
    static int line_len = 0;
    static char keys[AG_BUF];
    static int key_need = 0;
    static int key_got = 0;
    int i;

    for (i = 0; i < n; ++i)
    {
        if (key_need > 0)
        {
            keys[key_got++] = buf[i];
            if (key_got == key_need)
            {
                ag_busy_input();
                /* The other device has the control. */
                if (rm_sock < 0)
                    ag_keys((unsigned char *)keys, key_got);
                key_need = 0;
            }
            continue;
        }
        if (buf[i] != '\n')
        {
            if (line_len + 1 < (int)sizeof line)
                line[line_len++] = buf[i];
            continue;
        }
        line[line_len] = '\0';
        line_len = 0;
        if (strncmp(line, "KEY ", 4) == 0)
        {
            key_need = atoi(line + 4);
            key_got = 0;
            if (key_need < 0 || key_need > (int)sizeof keys)
                key_need = 0;
        }
        else
            ag_handle_line(line);
    }
}

    static void
ag_read_env(void)
{
    const char *rows_s = getenv("AVIM_AGENT_ROWS");
    const char *cols_s = getenv("AVIM_AGENT_COLS");
    const char *role = getenv("AVIM_HELPER_ROLE");

    if (rows_s != NULL && atoi(rows_s) > 0)
        ag_rows = atoi(rows_s);
    if (cols_s != NULL && atoi(cols_s) > 0)
        ag_cols = atoi(cols_s);
    ag_is_shell = role != NULL && strcmp(role, "shell") == 0;
}

/* The harness has ended.  Show the last of what it wrote and tell how it
 * ended. */
    static void
ag_send_exit(int status)
{
    char msg[64];
    int n;

    if (ag_vt != NULL)
    {
        vterm_screen_sync_end(ag_screen);
        ag_view = 0;
        ag_send_frame(0);
    }
    n = sprintf(msg, "EXIT %d\n", status);
    (void)queue_add(&ag_to_comp, msg, (size_t)n);
}

    static int
ag_hello(char *buf, size_t len)
{
    const char *token = getenv("AVIM_COMP_TOKEN");

    if (token == NULL)
        return 0;
    return vim_snprintf(buf, len, "HELLO %s %s\n",
            ag_is_shell ? "shell" : "agent", token);
}

/*
 * Processes, ptys and sockets {{{1
 */
#ifndef _WIN32

static int ag_master = -1;
static int ag_sock = -1;
static pid_t ag_pid = -1;
static volatile sig_atomic_t ag_chld;
static int rm_pass_on(int status);
static void rm_watch(fd_set *rf, fd_set *wf, int *maxfd, long *wait);
static void rm_turn(fd_set *rf);
static void rm_close(void);

    static void
ag_on_chld(int sig UNUSED)
{
    ag_chld = 1;
}

    static long
ag_now(void)
{
    struct timeval tv;

    gettimeofday(&tv, NULL);
    return (long)tv.tv_sec * 1000 + (long)(tv.tv_usec / 1000);
}

/* Write what "fd" takes now.  Returns 0 when it is closed. */
    static int
queue_flush(ag_queue_T *q, int fd)
{
    while (fd >= 0 && !queue_empty(q))
    {
        ssize_t n = write(fd, q->buf + q->off, q->len - q->off);

        if (n < 0 && errno == EINTR)
            continue;
        if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK))
            return 1;
        if (n <= 0)
            return 0;
        q->off += (size_t)n;
    }
    return 1;
}

    static int
ag_connect(void)
{
    const char *port_s = getenv("AVIM_COMP_PORT");
    struct sockaddr_in addr;
    int fd;
    char hello[128];
    int port, len;

    if (port_s == NULL)
        return -1;
    port = atoi(port_s);
    len = ag_hello(hello, sizeof hello);
    if (port <= 0 || len <= 0)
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
        int on = 1;

        (void)setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &on, sizeof on);
    }
    (void)queue_add(&ag_to_comp, hello, (size_t)len);
    return fd;
}

/*
 * The environment of the harness.  It runs in the emulator, not in the
 * terminal that aVim runs in, so $TERM has to name what the emulator does.
 * The connection to the compositor is not for programs that run in a panel.
 */
    static void
ag_child_env(void)
{
    static const char *const gone[] = {
        "AVIM_COMP_PORT", "AVIM_COMP_TOKEN", "AVIM_AGENT_ROWS",
        "AVIM_AGENT_COLS", "AVIM_AGENT_CMD", "AVIM_HELPER_ROLE",
        "LINES", "COLUMNS", NULL
    };
    int i;

    for (i = 0; gone[i] != NULL; ++i)
        unsetenv(gone[i]);
    setenv("TERM", "xterm-256color", 1);
    setenv("COLORTERM", "truecolor", 1);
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
    signal(SIGCHLD, ag_on_chld);
    ag_pid = fork();
    if (ag_pid < 0)
    {
        close(s);
        close(m);
        return -1;
    }
    if (ag_pid == 0)
    {
        signal(SIGCHLD, SIG_DFL);
        signal(SIGPIPE, SIG_DFL);
        (void)setsid();
        (void)ioctl(s, TIOCSCTTY, 0);
        (void)dup2(s, 0);
        (void)dup2(s, 1);
        (void)dup2(s, 2);
        if (s > 2)
            close(s);
        close(m);
        if (ag_sock >= 0)
            close(ag_sock);
        if (rm_sock >= 0)
            close(rm_sock);
        ag_child_env();
        if (ag_is_shell)
            execl(shell, shell, (char *)NULL);
        else
            execl(shell, shell, "-c", cmd, (char *)NULL);
        _exit(127);
    }
    close(s);
    ag_master = m;
    return 0;
}

    static void
ag_resize_child(void)
{
    struct winsize ws;

    if (ag_master < 0)
        return;
    memset(&ws, 0, sizeof ws);
    ws.ws_row = (unsigned short)ag_rows;
    ws.ws_col = (unsigned short)ag_cols;
    /* This sends SIGWINCH to the program in the foreground. */
    ioctl(ag_master, TIOCSWINSZ, &ws);
}

    static void
ag_stop_child(void)
{
    if (ag_pid > 1)
        kill(ag_pid, SIGTERM);
}

/*
 * Read what the harness wrote, not more than "max" bytes: a program that
 * never stops writing must not keep the keys and the screen waiting.
 * Returns 0 when the pty is closed.
 */
    static int
ag_read_pty(size_t max)
{
    static char buf[AG_BUF];
    size_t total = 0;

    while (total < max)
    {
        ssize_t n = read(ag_master, buf, sizeof buf);

        if (n < 0 && errno == EINTR)
            continue;
        if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK))
            return 1;
        if (n <= 0)
            return 0;
        ag_output(buf, (size_t)n);
        total += (size_t)n;
    }
    return 1;
}

/* Returns 0 when the compositor is gone. */
    static int
ag_read_sock(void)
{
    static char buf[AG_BUF];

    for (;;)
    {
        ssize_t n = read(ag_sock, buf, sizeof buf);

        if (n < 0 && errno == EINTR)
            continue;
        if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK))
            return 1;
        if (n <= 0)
            return 0;
        ag_feed(buf, (int)n);
    }
}

/*
 * Remote {{{1
 *
 * ":startserver" gives the sessions to another device.  The compositor passes
 * on where the server is, and this process connects to it: a second reader of
 * the same emulator.  The panel works as before, and when the server goes away
 * everything is as it was.
 *
 * The server gets lines with a number: the ones that scrolled off the top and
 * then the rows of the screen.  A line keeps its number when the screen
 * scrolls, so that only lines with another text are sent, also when a harness
 * clears everything and prints the whole thread again.
 */
#define RM_ROWS	    1000	/* the largest screen */
#define RM_LINES    (SB_LINES + RM_ROWS)
#define RM_ECHO	    1500	/* ms for a message to show up at the prompt */
#define RM_STOP	    3000	/* ms for the harness to end */
#define RM_START    10000	/* it did not start when it ends before this */

static ag_queue_T ag_to_srv;
static ag_queue_T rm_in;
static unsigned long long rm_hash[RM_LINES];	/* of line i at i % RM_LINES */
static int rm_sent_from = 0;	/* the lines the server has */
static int rm_sent_to = 0;
static int rm_sent_state[8];
static int rm_panel_rows = 0;	/* the size of the panel meanwhile */
static int rm_panel_cols = 0;
/* A message that was pasted and has to show up before Enter is typed. */
static char rm_find[64];
static int rm_found = 0;	/* how often it was there before */
static int rm_finding = 0;
static long rm_find_since = 0;
/* What to start once the harness has ended, and when that does not work. */
static char *rm_next = NULL;
static char *rm_back = NULL;
static char *rm_cmd = NULL;	/* what the panel started */
static long rm_when = 0;
static int rm_started = 0;

    static int
rm_say(const char *s)
{
    return queue_add(&ag_to_srv, s, strlen(s));
}

    static void
rm_restore_size(void)
{
    if (!rm_sized)
        return;
    rm_sized = 0;
    (void)ag_set_size(rm_panel_rows, rm_panel_cols);
    ag_busy_input();
    ag_resize_child();
    /* All of it, this also makes the panel take the size. */
    ag_sent_size[0] = ag_sent_size[1] = 0;
    ag_touch();
}

    static void
rm_close(void)
{
    if (rm_sock < 0)
        return;
    close(rm_sock);
    rm_sock = -1;
    ag_to_srv.len = ag_to_srv.off = 0;
    rm_in.len = rm_in.off = 0;
    rm_finding = 0;
    rm_restore_size();
}

    static void
rm_connect(int port, const char *token, int id)
{
    struct sockaddr_in addr;
    char buf[160];
    int fd, on = 1;

    rm_close();
    fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0)
        return;
    memset(&addr, 0, sizeof addr);
    addr.sin_family = AF_INET;
    addr.sin_port = htons((unsigned short)port);
    addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    if (fd >= FD_SETSIZE
            || connect(fd, (struct sockaddr *)&addr, sizeof addr) != 0)
    {
        close(fd);
        return;
    }
    (void)setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &on, sizeof on);
    (void)fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK);
    (void)fcntl(fd, F_SETFD, FD_CLOEXEC);
    rm_sock = fd;
    if (rm_cmd == NULL && getenv("AVIM_AGENT_CMD") != NULL)
        rm_cmd = strdup(getenv("AVIM_AGENT_CMD"));
    snprintf(buf, sizeof buf, "HELLO %s %d\nPID %ld\nCMD ", token, id,
            (long)ag_pid);
    (void)rm_say(buf);
    (void)rm_say(rm_cmd != NULL ? rm_cmd : "");
    (void)rm_say("\n");
    /* It has nothing yet. */
    rm_sent_from = rm_sent_to = 0;
    memset(rm_sent_state, -1, sizeof rm_sent_state);
    rm_low = 0;
    ag_scroll(-ag_view);
    if (!rm_dirty)
        rm_since = ag_now();
    rm_dirty = 1;
}

/* A line of the compositor.  Returns 1 when nothing else is to be done with
 * it. */
    static int
rm_local_line(const char *line)
{
    int a = 0, b = 0;
    char token[80];

    if (strncmp(line, "REMOTE ", 7) == 0)
    {
        if (sscanf(line + 7, "%d %79s %d", &a, token, &b) == 3)
            rm_connect(a, token, b);
        else
            rm_close();
        return 1;
    }
    if (!rm_sized || sscanf(line, "RESIZE %d %d", &a, &b) != 2)
        return 0;
    rm_panel_rows = a;
    rm_panel_cols = b;
    return 1;
}

    static unsigned long long
rm_hash_of(const char *s)
{
    unsigned long long h = 14695981039346656037ULL;

    for (; *s != '\0'; ++s)
        h = (h ^ (unsigned char)*s) * 1099511628211ULL;
    return h;
}

/*
 * Send the lines that changed, when it is time to.  Returns the number of
 * milliseconds until this has to be called again, -1 for no limit.
 */
    static long
rm_publish(void)
{
    static ag_queue_T text;
    int state[8];
    VTermMouseState mouse;
    VTermPos pos;
    int visible, i, count = 0;
    int screen = rm_base + sb_count;	/* the first row */
    int total = screen + ag_rows;
    char num[96];

    /* The screen is not complete, or the server is behind. */
    if (!rm_dirty || !queue_empty(&ag_to_srv)
            || vterm_screen_sync_active(ag_screen))
        return -1;
    if (ag_since(ag_dirty_last) < FRAME_QUIET
            && ag_since(rm_since) < FRAME_MAX)
        return FRAME_QUIET - ag_since(ag_dirty_last);
    rm_dirty = 0;
    rows_encode();
    text.len = text.off = 0;
    for (i = rm_low > rm_base ? rm_low : rm_base; i < total; ++i)
    {
        const char *line = i < screen ? *sb_get(i - rm_base)
            : i - screen < row_alloc ? row_enc[i - screen] : NULL;
        unsigned long long h;

        if (line == NULL)
            line = "";
        h = rm_hash_of(line);
        if (i >= rm_sent_from && i < rm_sent_to && rm_hash[i % RM_LINES] == h)
            continue;
        rm_hash[i % RM_LINES] = h;
        ++count;
        (void)queue_add(&text, num, (size_t)sprintf(num, "%d ", i));
        (void)queue_add(&text, line, strlen(line));
        (void)queue_add(&text, "\n", 1);
    }
    if (!vterm_screen_sync_cursor(ag_screen, &pos, &visible))
    {
        vterm_state_get_cursorpos(vterm_obtain_state(ag_vt), &pos);
        visible = vterm_state_get_cursorvisible(vterm_obtain_state(ag_vt));
    }
    vterm_state_get_mousestate(vterm_obtain_state(ag_vt), &mouse);
    state[0] = rm_base;
    state[1] = total;
    state[2] = ag_rows;
    state[3] = ag_cols;
    state[4] = (ag_altscreen ? 1 : 0) | (mouse.flags != 0 ? 2 : 0);
    state[5] = pos.row;
    state[6] = pos.col;
    state[7] = visible != 0;
    rm_low = screen;
    rm_sent_from = rm_base;
    rm_sent_to = total;
    if (count == 0 && memcmp(state, rm_sent_state, sizeof state) == 0)
        return -1;
    memcpy(rm_sent_state, state, sizeof state);
    (void)queue_add(&ag_to_srv, num, (size_t)snprintf(num, sizeof num,
                "FRAME %d %d %d %d %d %d %d %d %d\n", state[0], state[1],
                state[2], state[3], state[4], state[5], state[6], state[7],
                count));
    if (text.len > 0)
        (void)queue_add(&ag_to_srv, text.buf, text.len);
    (void)rm_say("END\n");
    return -1;
}

/*
 * How often "what" is on the screen.  Blanks do not count: the harness breaks
 * lines where it wants.
 */
    static int
rm_count(const char *what)
{
    static ag_queue_T text;
    const char *s;
    int row, count = 0;

    rows_encode();
    text.len = text.off = 0;
    for (row = 0; row < ag_rows && row < row_alloc; ++row)
        for (s = row_enc[row]; s != NULL && *s != '\0'; ++s)
        {
            if (*s == ROW_COLOR && strlen(s) >= 15)
                s += 14;
            else if ((unsigned char)*s > ' ')
                (void)queue_add(&text, s, 1);
        }
    if (!queue_add(&text, "", 1))
        return 0;
    for (s = text.buf; (s = strstr(s, what)) != NULL; ++s)
        ++count;
    return count;
}

/* All that shows that a message is at the prompt: its start, or what Claude
 * and Copilot show in place of a long one. */
    static int
rm_count_message(void)
{
    return (rm_find[0] == '\0' ? 0 : rm_count(rm_find)) + rm_count("[Paste");
}

/*
 * Type the message "s" and Enter.  The Enter has to wait for the message to be
 * at the prompt.  When the harness asks something it does not take a message,
 * and the Enter would be an answer to that.
 */
    static void
rm_message(const char *s, int n)
{
    int i, u = 0;

    for (i = 0; i < n && u < 24; ++i)
    {
        unsigned char c = (unsigned char)s[i];

        if (c == '\n' && u > 0)
            break;
        if (c > ' ' && c != 0x7f)
            rm_find[u++] = (char)c;
    }
    /* Not half a character. */
    while (u > 0 && i < n && ((unsigned char)s[i] & 0xc0) == 0x80
            && ((unsigned char)rm_find[u - 1] & 0x80) != 0)
    {
        int lead = ((unsigned char)rm_find[--u] & 0xc0) == 0xc0;

        if (lead)
            break;
    }
    rm_find[u] = '\0';
    rm_found = rm_count_message();
    vterm_keyboard_start_paste(ag_vt);
    for (i = 0; i < n; ++i)
        /* Nothing in it can end the paste. */
        if (s[i] != 0x1b)
            ag_reply(s + i, 1, NULL);
    vterm_keyboard_end_paste(ag_vt);
    rm_finding = 1;
    rm_find_since = ag_now();
}

    static void
rm_message_turn(void)
{
    if (!rm_finding)
        return;
    if (rm_count_message() > rm_found)
    {
        ag_keys((const unsigned char *)"\r", 1);
        (void)rm_say("SAID 1\n");
    }
    else if (ag_since(rm_find_since) < RM_ECHO)
        return;
    else
        (void)rm_say("SAID 0\n");
    rm_finding = 0;
}

/* End the harness and start "cmd" in its place, "back" when that fails. */
    static void
rm_restart(const char *cmd, const char *back)
{
    free(rm_next);
    free(rm_back);
    rm_next = strdup(cmd);
    rm_back = strdup(back);
    rm_when = ag_now();
    ag_stop_child();
}

/*
 * The harness has ended.  Returns 1 when another one was started in its place:
 * the panel does not notice.
 */
    static int
rm_pass_on(int status)
{
    char *cmd = rm_next;

    if (cmd == NULL && rm_started && rm_back != NULL && status != 0
            && ag_since(rm_when) < RM_START)
    {
        /* It did not start.  Go on with what was there before. */
        cmd = rm_back;
        rm_back = NULL;
        (void)rm_say("RESTARTED 0\n");
    }
    if (cmd == NULL)
        return 0;
    rm_next = NULL;
    rm_started = rm_back != NULL;
    rm_when = ag_now();
    (void)ag_read_pty(4 * AG_BUF);
    close(ag_master);
    ag_master = -1;
    ag_to_pty.len = ag_to_pty.off = 0;
    (void)ag_sb_clear(NULL);
    vterm_free(ag_vt);
    ag_vt = NULL;
    ag_altscreen = 0;
    ag_pasting = 0;
    ag_sync_seen = 0;
    setenv("AVIM_AGENT_CMD", cmd, 1);
    free(cmd);
    if (!ag_start_vterm() || ag_open_pty(ag_rows, ag_cols) != 0)
        return 0;
    fcntl(ag_master, F_SETFL, fcntl(ag_master, F_GETFL) | O_NONBLOCK);
    if (rm_sock >= 0)
    {
        char buf[64];

        snprintf(buf, sizeof buf, "PID %ld\n%s", (long)ag_pid,
                rm_started ? "RESTARTED 1\n" : "");
        (void)rm_say(buf);
    }
    ag_touch();
    return 1;
}

/* Take what the server sent: a word and a number, then as many bytes. */
    static void
rm_take(void)
{
    for (;;)
    {
        char *s = rm_in.buf + rm_in.off;
        size_t have = rm_in.len - rm_in.off;
        char *nl = have > 0 ? memchr(s, '\n', have) : NULL;
        int a = 0, b = 0;
        size_t head;

        if (nl == NULL)
            return;
        *nl = '\0';
        head = (size_t)(nl + 1 - s);
        if (sscanf(s, "SIZE %d %d", &a, &b) == 2)
        {
            rm_in.off += head;
            if (!rm_sized)
            {
                rm_panel_rows = ag_rows;
                rm_panel_cols = ag_cols;
                rm_sized = 1;
            }
            if (ag_set_size(a > RM_ROWS ? RM_ROWS : a, b))
            {
                ag_busy_input();
                ag_resize_child();
            }
            continue;
        }
        if (sscanf(s, "%*s %d", &a) != 1 || a < 0)
        {
            rm_in.off += head;
            continue;
        }
        if (have - head < (size_t)a)
        {
            *nl = '\n';		/* the rest still comes */
            return;
        }
        rm_in.off += head + (size_t)a;
        ag_busy_input();
        if (strncmp(s, "KEY ", 4) == 0)
            ag_keys((unsigned char *)nl + 1, a);
        else if (strncmp(s, "SAY ", 4) == 0)
            rm_message(nl + 1, a);
        else if (strncmp(s, "RESTART ", 8) == 0 && a > 1)
        {
            /* Two commands, with a NUL between them. */
            char *two = malloc((size_t)a + 1);
            size_t n;

            if (two == NULL)
                continue;
            memcpy(two, nl + 1, (size_t)a);
            two[a] = '\0';
            n = strlen(two);
            rm_restart(two, n < (size_t)a ? two + n + 1 : "");
            free(two);
        }
    }
}

/* What the main loop has to wait for. */
    static void
rm_watch(fd_set *rf, fd_set *wf, int *maxfd, long *wait)
{
    long ms = -1;

    if (rm_next != NULL && ag_since(rm_when) >= RM_STOP && ag_pid > 1)
    {
        kill(-ag_pid, SIGKILL);
        rm_when = ag_now();
    }
    if (rm_sock < 0)
        return;
    rm_message_turn();
    ms = rm_publish();
    if (rm_finding && (ms < 0 || ms > 20))
        ms = 20;
    if (ms >= 0 && (*wait < 0 || ms < *wait))
        *wait = ms;
    if (!queue_flush(&ag_to_srv, rm_sock))
    {
        rm_close();
        *wait = 0;
        return;
    }
    FD_SET(rm_sock, rf);
    if (!queue_empty(&ag_to_srv))
        FD_SET(rm_sock, wf);
    if (rm_sock > *maxfd)
        *maxfd = rm_sock;
}

    static void
rm_turn(fd_set *rf)
{
    static char buf[AG_BUF];

    if (rm_sock < 0 || rf == NULL || !FD_ISSET(rm_sock, rf))
        return;
    for (;;)
    {
        ssize_t n = read(rm_sock, buf, sizeof buf);

        if (n < 0 && errno == EINTR)
            continue;
        if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK))
            break;
        if (n <= 0 || !queue_add(&rm_in, buf, (size_t)n))
        {
            /* The server is gone, go on as before. */
            rm_close();
            return;
        }
    }
    rm_take();
}

    static void
agent_unix(void)
{
    int status = 1;
    int pty_open = 1;
    int i;

    signal(SIGPIPE, SIG_IGN);
    ag_read_env();
    ag_sock = ag_connect();
    if (ag_sock < 0)
        exit(127);
    if (!ag_start_vterm())
        exit(127);
    if (ag_open_pty(ag_rows, ag_cols) != 0)
        exit(127);
    fcntl(ag_master, F_SETFL, fcntl(ag_master, F_GETFL) | O_NONBLOCK);
    fcntl(ag_sock, F_SETFL, fcntl(ag_sock, F_GETFL) | O_NONBLOCK);

    while (ag_pid > 0)
    {
        fd_set rf, wf;
        int maxfd = ag_sock;
        struct timeval tv;
        long wait;
        int pr;

        if (ag_chld)
        {
            int st = 0;
            pid_t w;

            ag_chld = 0;
            w = waitpid(ag_pid, &st, WNOHANG);
            if (w == ag_pid)
            {
                if (WIFEXITED(st))
                    status = WEXITSTATUS(st);
                else if (WIFSIGNALED(st))
                    status = 128 + WTERMSIG(st);
                if (rm_pass_on(status))
                {
                    pty_open = 1;
                    continue;
                }
                ag_pid = -1;
                break;
            }
        }
        wait = ag_publish();
        ag_busy_tell();
        if (!queue_flush(&ag_to_comp, ag_sock))
            break;
        if (!queue_flush(&ag_to_pty, ag_master))
            pty_open = 0;

        FD_ZERO(&rf);
        FD_ZERO(&wf);
        FD_SET(ag_sock, &rf);
        if (!queue_empty(&ag_to_comp))
            FD_SET(ag_sock, &wf);
        if (pty_open)
        {
            FD_SET(ag_master, &rf);
            if (!queue_empty(&ag_to_pty))
                FD_SET(ag_master, &wf);
            if (ag_master > maxfd)
                maxfd = ag_master;
        }
        rm_watch(&rf, &wf, &maxfd, &wait);
        /* SIGCHLD can arrive just before select(). */
        if (wait < 0 || wait > 250)
            wait = 250;
        tv.tv_sec = 0;
        tv.tv_usec = (int)wait * 1000;
        pr = select(maxfd + 1, &rf, &wf, NULL, &tv);
        if (pr < 0)
        {
            if (errno == EINTR)
                continue;
            break;
        }
        if (pr == 0)
            ag_chld = 1;
        if (pr > 0 && FD_ISSET(ag_sock, &rf) && !ag_read_sock())
            break;
        /* A closed pty is not the end, the exit status still comes. */
        if (pr > 0 && pty_open && FD_ISSET(ag_master, &rf)
                && !ag_read_pty(4 * AG_BUF))
            pty_open = 0;
        rm_turn(pr > 0 ? &rf : NULL);
    }

    rm_close();
    if (ag_pid <= 0)
    {
        if (pty_open)
            (void)ag_read_pty(64 * AG_BUF);
        ag_send_exit(status);
        for (i = 0; i < 100 && !queue_empty(&ag_to_comp); ++i)
        {
            struct timeval tv;
            fd_set wf;

            if (!queue_flush(&ag_to_comp, ag_sock))
                break;
            FD_ZERO(&wf);
            FD_SET(ag_sock, &wf);
            tv.tv_sec = 0;
            tv.tv_usec = 20000;
            (void)select(ag_sock + 1, NULL, &wf, NULL, &tv);
        }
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
static HANDLE ag_in = NULL;
static HANDLE ag_out = NULL;
static HPCON ag_hpc = NULL;
static HANDLE ag_proc = NULL;
static SOCKET ag_sock = INVALID_SOCKET;
static HANDLE ag_sock_event = NULL;

/* A pipe cannot be waited for.  A thread reads it and tells when there is
 * something in "ag_got". */
static HANDLE ag_got_event = NULL;
static HANDLE ag_took_event = NULL;
static char ag_got[AG_BUF];
static volatile DWORD ag_got_len = 0;
static volatile int ag_got_closed = 0;

    static long
ag_now(void)
{
    return (long)(GetTickCount() & 0x7fffffff);
}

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

    static DWORD WINAPI
ag_reader(LPVOID arg UNUSED)
{
    for (;;)
    {
        DWORD n = 0;

        if (!ReadFile(ag_out, ag_got, sizeof ag_got, &n, NULL) || n == 0)
            break;
        ag_got_len = n;
        SetEvent(ag_got_event);
        WaitForSingleObject(ag_took_event, INFINITE);
    }
    ag_got_closed = 1;
    SetEvent(ag_got_event);
    return 0;
}

/* Returns 0 when the compositor is gone. */
    static int
ag_flush_sock(void)
{
    while (!queue_empty(&ag_to_comp))
    {
        int n = send(ag_sock, ag_to_comp.buf + ag_to_comp.off,
                (int)(ag_to_comp.len - ag_to_comp.off), 0);

        if (n == SOCKET_ERROR)
            return WSAGetLastError() == WSAEWOULDBLOCK;
        if (n == 0)
            return 0;
        ag_to_comp.off += (size_t)n;
    }
    return 1;
}

    static void
ag_flush_pty(void)
{
    while (ag_in != NULL && !queue_empty(&ag_to_pty))
    {
        DWORD wrote = 0;

        if (!WriteFile(ag_in, ag_to_pty.buf + ag_to_pty.off,
                    (DWORD)(ag_to_pty.len - ag_to_pty.off), &wrote, NULL)
                || wrote == 0)
        {
            ag_to_pty.off = ag_to_pty.len;
            return;
        }
        ag_to_pty.off += wrote;
    }
}

    static int
ag_connect(void)
{
    const char *port_s = getenv("AVIM_COMP_PORT");
    struct sockaddr_in addr;
    SOCKET fd;
    char hello[128];
    int port, len;
    int on = 1;
    WSADATA wsa;

    if (port_s == NULL)
        return -1;
    port = atoi(port_s);
    len = ag_hello(hello, sizeof hello);
    if (port <= 0 || len <= 0)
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
    (void)setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, (char *)&on, sizeof on);
    ag_sock_event = WSACreateEvent();
    /* This also makes the socket non-blocking. */
    WSAEventSelect(fd, ag_sock_event, FD_READ | FD_WRITE | FD_CLOSE);
    ag_sock = fd;
    (void)queue_add(&ag_to_comp, hello, (size_t)len);
    return 0;
}

/*
 * The connection to the compositor is not for programs that run in a panel.
 */
    static void
ag_child_env(void)
{
    SetEnvironmentVariableA("AVIM_COMP_PORT", NULL);
    SetEnvironmentVariableA("AVIM_COMP_TOKEN", NULL);
    SetEnvironmentVariableA("AVIM_AGENT_ROWS", NULL);
    SetEnvironmentVariableA("AVIM_AGENT_COLS", NULL);
    SetEnvironmentVariableA("AVIM_AGENT_CMD", NULL);
    SetEnvironmentVariableA("AVIM_HELPER_ROLE", NULL);
    SetEnvironmentVariableA("COLORTERM", "truecolor");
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
    job = getenv("AVIM_AGENT_CMD");
    if (ag_is_shell)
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
    ag_child_env();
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
ag_resize_child(void)
{
    COORD sz;

    if (ag_hpc == NULL || pResizePseudoConsole == NULL)
        return;
    sz.X = (SHORT)ag_cols;
    sz.Y = (SHORT)ag_rows;
    pResizePseudoConsole(ag_hpc, sz);
}

    static void
ag_stop_child(void)
{
    if (ag_proc != NULL)
        TerminateProcess(ag_proc, 1);
}

/* Returns 0 when the compositor is gone. */
    static int
ag_read_sock(void)
{
    static char buf[AG_BUF];

    for (;;)
    {
        int n = recv(ag_sock, buf, sizeof buf, 0);

        if (n == SOCKET_ERROR)
            return WSAGetLastError() == WSAEWOULDBLOCK;
        if (n == 0)
            return 0;
        ag_feed(buf, n);
    }
}

/* Take what the reader thread got.  Returns 0 when there was nothing. */
    static int
ag_take_output(DWORD wait)
{
    DWORD n;

    if (WaitForSingleObject(ag_got_event, wait) != WAIT_OBJECT_0)
        return 0;
    n = ag_got_len;
    ag_got_len = 0;
    if (n == 0)
        return 0;
    ag_output(ag_got, n);
    SetEvent(ag_took_event);
    return 1;
}

    static void
agent_win(void)
{
    int status = 1;
    int ended = 0;
    HANDLE thread;
    DWORD tid;
    int i;

    ag_read_env();
    if (ag_connect() != 0)
        exit(127);
    if (!ag_start_vterm())
        exit(127);
    if (ag_open_conpty(ag_rows, ag_cols) != 0)
        exit(127);
    ag_got_event = CreateEvent(NULL, FALSE, FALSE, NULL);
    ag_took_event = CreateEvent(NULL, FALSE, FALSE, NULL);
    if (ag_got_event == NULL || ag_took_event == NULL)
        exit(127);
    thread = CreateThread(NULL, 0, ag_reader, NULL, 0, &tid);
    if (thread == NULL)
        exit(127);

    while (!ended)
    {
        HANDLE waits[3];
        DWORD nwaits = 0;
        long wait = ag_publish();
        DWORD code = 1;

        ag_busy_tell();
        if (!ag_flush_sock())
            break;
        ag_flush_pty();
        waits[nwaits++] = ag_proc;
        waits[nwaits++] = ag_sock_event;
        if (!ag_got_closed)
            waits[nwaits++] = ag_got_event;
        (void)WaitForMultipleObjects(nwaits, waits, FALSE,
                wait < 0 ? 1000 : (DWORD)wait);
        ResetEvent(ag_sock_event);
        if (!ag_read_sock())
            break;
        for (i = 0; i < 4 && ag_take_output(0); ++i)
            ;
        if (WaitForSingleObject(ag_proc, 0) == WAIT_OBJECT_0)
        {
            if (GetExitCodeProcess(ag_proc, &code))
                status = (int)code;
            ended = 1;
        }
    }

    if (ended)
    {
        /* The console host may still be drawing the last of it. */
        for (i = 0; i < 64 && ag_take_output(50); ++i)
            ;
        ag_send_exit(status);
        for (i = 0; i < 100 && ag_flush_sock() && !queue_empty(&ag_to_comp);
                ++i)
            Sleep(20);
    }
    /* Closing the console ends the programs that still run in it.  The reader
     * thread has to keep taking the output, or this would wait for it. */
    SetEvent(ag_took_event);
    if (ag_hpc != NULL && pClosePseudoConsole != NULL)
        pClosePseudoConsole(ag_hpc);
    if (ag_in != NULL)
        CloseHandle(ag_in);
    if (ag_sock != INVALID_SOCKET)
        closesocket(ag_sock);
    exit(status);
}

#endif

#endif /* FEAT_TERMINAL */

    void
avimagent_run(int argc, char **argv)
{
    (void)argc;
    (void)argv;

#ifdef FEAT_TERMINAL
    /* The helper starts before option defaults are installed.  libvterm asks
     * utf_char2cells() for the width of every non-ASCII character, and that
     * reads 'ambiwidth' and 'emoji'.  A NULL 'ambiwidth' crashes on the first
     * box-drawing character a harness prints.  'emoji' stays off: it makes
     * characters wide that take one cell in a terminal, such as U+23FA. */
    if (p_ambw == NULL)
        p_ambw = (char_u *)"single";
    utf_panel_widths = true;

# ifndef _WIN32
    agent_unix();
# else
    agent_win();
# endif
#else
    /* No panels without the +terminal feature. */
    exit(127);
#endif
}
