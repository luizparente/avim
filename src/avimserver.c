/* vi:set ts=8 sts=4 sw=4 et:
 *
 * aVim remote server.
 *
 * ":startserver" makes the session parent start this process.  It serves one
 * web page to the devices in the local network, and shows the agents of the
 * sessions on it.
 *
 *     browser <--- network ---> this process <--- loopback ---> agent helpers
 *                                     |
 *                                  parent <--- loopback ---> editors
 *
 * The helpers, which own the screens of the agents, connect here.  A key goes
 * from the browser to the helper and the answer comes back without the editor
 * or the parent having a part in it.  The parent is only asked for what it
 * does itself: the list of the sessions, starting one and closing one.
 *
 * There is one thread and nothing in it blocks.  Every line of every screen is
 * kept here with the number of the frame that changed it.  A browser says what
 * it has, and gets what is newer.  When it is slower than the agent it gets
 * fewer frames, never old ones: a frame is made when there is room to send it.
 *
 * The link in the QR code ends in a key.  It is behind a "#", so a browser
 * never sends it.  All that goes over the network after the page itself is
 * encrypted with it, in both directions, and a browser that does not have the
 * key gets nothing.
 */

#ifndef _WIN32
# define _GNU_SOURCE
# ifdef __APPLE__
#  define _DARWIN_C_SOURCE
# endif
#endif

#include "avimserver.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#ifndef _WIN32

#include <arpa/inet.h>
#include <ctype.h>
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <ifaddrs.h>
#include <limits.h>
#include <net/if.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <poll.h>
#include <signal.h>
#include <stdarg.h>
#include <stdint.h>
#include <strings.h>
#include <sys/resource.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

#ifndef MSG_NOSIGNAL
# define MSG_NOSIGNAL 0
#endif

#define SV_SESS     32              /* sessions, SUP_MAX in avimsup.c */
#define SV_CONN     40              /* connections from the network */
#define SV_DEVICES  8               /* of those, the ones that have the key */
#define SV_LINES    12288           /* the lines kept of one session, more
                                     * than SB_LINES in avimagent.c and the
                                     * rows of a screen */
#define SV_SCANS    12              /* things looked up at the same time */
#define SV_FILE     (512 * 1024)    /* bytes shown of a file */
#define SV_PORT     2846            /* "AVIM" on the keys of a phone */
#define SV_HEAD     8192            /* longest request */
#define SV_MESSAGE  (1024 * 1024)   /* longest message from a browser */
#define SV_LOGIN    10000           /* ms to show the key */
#define SV_LOWAT    16384           /* bytes that may wait in the kernel */

/* The lines above the screen that a browser gets before it asks. */
#define SV_TAIL     200

/*
 * Time, memory and buffers {{{1
 */
    static long long
now_ms(void)
{
    struct timespec ts;

    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (long long)ts.tv_sec * 1000 + ts.tv_nsec / 1000000;
}

typedef struct
{
    char    *s;
    size_t  len;
    size_t  off;                    /* what was taken already */
    size_t  size;
} buf_T;

/* Make room for "n" more bytes.  Returns 0 when out of memory. */
    static int
buf_room(buf_T *b, size_t n)
{
    size_t size;
    char *grown;

    if (b->off > 0 && (b->off == b->len || b->len + n > b->size))
    {
        memmove(b->s, b->s + b->off, b->len - b->off);
        b->len -= b->off;
        b->off = 0;
    }
    if (b->len + n <= b->size)
        return 1;
    size = b->size < 1024 ? 1024 : b->size;
    while (size < b->len + n)
        size *= 2;
    grown = realloc(b->s, size);
    if (grown == NULL)
        return 0;
    b->s = grown;
    b->size = size;
    return 1;
}

    static int
buf_add(buf_T *b, const void *s, size_t n)
{
    if (!buf_room(b, n))
        return 0;
    memcpy(b->s + b->len, s, n);
    b->len += n;
    return 1;
}

    static int
buf_fmt(buf_T *b, const char *fmt, ...)
{
    char text[512];
    va_list ap;
    int n;

    va_start(ap, fmt);
    n = vsnprintf(text, sizeof text, fmt, ap);
    va_end(ap);
    if (n < 0)
        return 0;
    return buf_add(b, text, (size_t)n < sizeof text ? (size_t)n
                                                        : sizeof text - 1);
}

    static void
buf_free(buf_T *b)
{
    free(b->s);
    memset(b, 0, sizeof *b);
}

    static int
buf_empty(const buf_T *b)
{
    return b->off >= b->len;
}

/* Send what "fd" takes now.  Returns 0 when it is closed. */
    static int
buf_flush(buf_T *b, int fd)
{
    while (!buf_empty(b))
    {
        ssize_t n = send(fd, b->s + b->off, b->len - b->off, MSG_NOSIGNAL);

        if (n < 0 && errno == EINTR)
            continue;
        if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK))
            return 1;
        if (n <= 0)
            return 0;
        b->off += (size_t)n;
    }
    b->off = b->len = 0;
    return 1;
}

    static int
random_bytes(void *to, size_t n)
{
    int fd = open("/dev/urandom", O_RDONLY | O_CLOEXEC);
    size_t got = 0;

    while (fd >= 0 && got < n)
    {
        ssize_t r = read(fd, (char *)to + got, n - got);

        if (r < 0 && errno == EINTR)
            continue;
        if (r <= 0)
            break;
        got += (size_t)r;
    }
    if (fd >= 0)
        close(fd);
    return got == n;
}

    static void
fd_setup(int fd)
{
    int on = 1;

    (void)fcntl(fd, F_SETFD, FD_CLOEXEC);
    (void)fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK);
    (void)setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &on, sizeof on);
#ifdef SO_NOSIGPIPE
    (void)setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, sizeof on);
#endif
}

/*
 * Encryption {{{1
 *
 * ChaCha20 and Poly1305 as in RFC 8439.  The page has the same code in
 * JavaScript: a browser only gives a page its own cryptography over https.
 *
 * Both sides choose a random number when they connect.  The key of each
 * direction comes from those and the key in the link, so what was recorded of
 * another connection cannot be played back.  The messages are counted, and the
 * count is the nonce: none can be left out, repeated or moved.
 */
#define KEY_BYTES 16                /* in the link */
#define TAG_BYTES 16

    static uint32_t
get32(const unsigned char *p)
{
    return (uint32_t)p[0] | (uint32_t)p[1] << 8 | (uint32_t)p[2] << 16
                                                    | (uint32_t)p[3] << 24;
}

    static void
put32(unsigned char *p, uint32_t v)
{
    p[0] = (unsigned char)v;
    p[1] = (unsigned char)(v >> 8);
    p[2] = (unsigned char)(v >> 16);
    p[3] = (unsigned char)(v >> 24);
}

#define ROTL(v, n) ((v) << (n) | (v) >> (32 - (n)))
#define QUARTER(a, b, c, d) \
    x[a] += x[b]; x[d] = ROTL(x[d] ^ x[a], 16); \
    x[c] += x[d]; x[b] = ROTL(x[b] ^ x[c], 12); \
    x[a] += x[b]; x[d] = ROTL(x[d] ^ x[a], 8); \
    x[c] += x[d]; x[b] = ROTL(x[b] ^ x[c], 7);

    static void
chacha_rounds(uint32_t *x)
{
    int i;

    for (i = 0; i < 10; ++i)
    {
        QUARTER(0, 4, 8, 12)
        QUARTER(1, 5, 9, 13)
        QUARTER(2, 6, 10, 14)
        QUARTER(3, 7, 11, 15)
        QUARTER(0, 5, 10, 15)
        QUARTER(1, 6, 11, 12)
        QUARTER(2, 7, 8, 13)
        QUARTER(3, 4, 9, 14)
    }
}

    static void
chacha_init(uint32_t *x, const unsigned char *key)
{
    int i;

    x[0] = 0x61707865;
    x[1] = 0x3320646e;
    x[2] = 0x79622d32;
    x[3] = 0x6b206574;
    for (i = 0; i < 8; ++i)
        x[4 + i] = get32(key + i * 4);
}

/* HChaCha20: a new key from "key" and 16 bytes. */
    static void
chacha_derive(const unsigned char *key, const unsigned char *from,
        unsigned char *out)
{
    uint32_t x[16];
    int i;

    chacha_init(x, key);
    for (i = 0; i < 4; ++i)
        x[12 + i] = get32(from + i * 4);
    chacha_rounds(x);
    for (i = 0; i < 4; ++i)
    {
        put32(out + i * 4, x[i]);
        put32(out + 16 + i * 4, x[12 + i]);
    }
}

    static void
chacha_xor(const unsigned char *key, unsigned long long count, uint32_t block,
        unsigned char *s, size_t n)
{
    uint32_t start[16], x[16];
    unsigned char pad[64];
    size_t i;

    chacha_init(start, key);
    start[12] = block;
    start[13] = 0;
    start[14] = (uint32_t)count;
    start[15] = (uint32_t)(count >> 32);
    while (n > 0)
    {
        size_t part = n < 64 ? n : 64;

        memcpy(x, start, sizeof x);
        chacha_rounds(x);
        for (i = 0; i < 16; ++i)
            put32(pad + i * 4, x[i] + start[i]);
        for (i = 0; i < part; ++i)
            s[i] ^= pad[i];
        ++start[12];
        s += part;
        n -= part;
    }
}

typedef struct
{
    uint32_t r[5], h[5], s[4];
} poly_T;

    static void
poly_init(poly_T *p, const unsigned char *key)
{
    memset(p, 0, sizeof *p);
    p->r[0] = get32(key) & 0x3ffffff;
    p->r[1] = (get32(key + 3) >> 2) & 0x3ffff03;
    p->r[2] = (get32(key + 6) >> 4) & 0x3ffc0ff;
    p->r[3] = (get32(key + 9) >> 6) & 0x3f03fff;
    p->r[4] = (get32(key + 12) >> 8) & 0x00fffff;
    p->s[0] = get32(key + 16);
    p->s[1] = get32(key + 20);
    p->s[2] = get32(key + 24);
    p->s[3] = get32(key + 28);
}

/* Add "n" bytes, with zeros up to a multiple of 16. */
    static void
poly_add(poly_T *p, const unsigned char *s, size_t n)
{
    const uint32_t *r = p->r;
    uint32_t *h = p->h;
    uint32_t s1 = r[1] * 5, s2 = r[2] * 5, s3 = r[3] * 5, s4 = r[4] * 5;

    while (n > 0)
    {
        unsigned char block[16];
        size_t part = n < 16 ? n : 16;
        uint64_t d0, d1, d2, d3, d4, c;

        memset(block, 0, sizeof block);
        memcpy(block, s, part);
        h[0] += get32(block) & 0x3ffffff;
        h[1] += (get32(block + 3) >> 2) & 0x3ffffff;
        h[2] += (get32(block + 6) >> 4) & 0x3ffffff;
        h[3] += (get32(block + 9) >> 6) & 0x3ffffff;
        h[4] += (get32(block + 12) >> 8) | 1 << 24;

#define M(a, b) ((uint64_t)(a) * (b))
        d0 = M(h[0], r[0]) + M(h[1], s4) + M(h[2], s3) + M(h[3], s2)
                                                            + M(h[4], s1);
        d1 = M(h[0], r[1]) + M(h[1], r[0]) + M(h[2], s4) + M(h[3], s3)
                                                            + M(h[4], s2);
        d2 = M(h[0], r[2]) + M(h[1], r[1]) + M(h[2], r[0]) + M(h[3], s4)
                                                            + M(h[4], s3);
        d3 = M(h[0], r[3]) + M(h[1], r[2]) + M(h[2], r[1]) + M(h[3], r[0])
                                                            + M(h[4], s4);
        d4 = M(h[0], r[4]) + M(h[1], r[3]) + M(h[2], r[2]) + M(h[3], r[1])
                                                            + M(h[4], r[0]);
#undef M
        c = d0 >> 26;
        h[0] = (uint32_t)d0 & 0x3ffffff;
        d1 += c;
        c = d1 >> 26;
        h[1] = (uint32_t)d1 & 0x3ffffff;
        d2 += c;
        c = d2 >> 26;
        h[2] = (uint32_t)d2 & 0x3ffffff;
        d3 += c;
        c = d3 >> 26;
        h[3] = (uint32_t)d3 & 0x3ffffff;
        d4 += c;
        c = d4 >> 26;
        h[4] = (uint32_t)d4 & 0x3ffffff;
        h[0] += (uint32_t)c * 5;
        h[1] += h[0] >> 26;
        h[0] &= 0x3ffffff;
        s += part;
        n -= part;
    }
}

    static void
poly_end(poly_T *p, unsigned char *tag)
{
    uint32_t *h = p->h;
    uint32_t g[5], c, mask;
    uint64_t f;
    int i;

    for (i = 0, c = 0; i < 10; ++i)
    {
        /* Twice around takes every carry along. */
        h[i % 5] += c;
        c = h[i % 5] >> 26;
        h[i % 5] &= 0x3ffffff;
        if (i % 5 == 4)
            c *= 5;
    }
    h[0] += c;

    /* h - (2^130 - 5), used when that is not negative */
    for (i = 0, c = 5; i < 5; ++i)
    {
        g[i] = h[i] + c;
        c = g[i] >> 26;
        g[i] &= 0x3ffffff;
    }
    mask = 0 - c;
    for (i = 0; i < 5; ++i)
        h[i] = (h[i] & ~mask) | (g[i] & mask);

    f = (uint64_t)(h[0] | h[1] << 26) + p->s[0];
    put32(tag, (uint32_t)f);
    f = (uint64_t)(h[1] >> 6 | h[2] << 20) + p->s[1] + (f >> 32);
    put32(tag + 4, (uint32_t)f);
    f = (uint64_t)(h[2] >> 12 | h[3] << 14) + p->s[2] + (f >> 32);
    put32(tag + 8, (uint32_t)f);
    f = (uint64_t)(h[3] >> 18 | h[4] << 8) + p->s[3] + (f >> 32);
    put32(tag + 12, (uint32_t)f);
}

    static void
seal_tag(const unsigned char *key, unsigned long long count,
        const unsigned char *s, size_t n, unsigned char *tag)
{
    unsigned char one[32], lens[16];
    poly_T p;

    memset(one, 0, sizeof one);
    chacha_xor(key, count, 0, one, sizeof one);
    poly_init(&p, one);
    poly_add(&p, s, n);
    memset(lens, 0, sizeof lens);
    put32(lens + 8, (uint32_t)n);
    put32(lens + 12, (uint32_t)((uint64_t)n >> 32));
    poly_add(&p, lens, sizeof lens);
    poly_end(&p, tag);
}

/* Encrypt "n" bytes in place, the tag goes after them. */
    static void
seal(const unsigned char *key, unsigned long long count, unsigned char *s,
        size_t n)
{
    chacha_xor(key, count, 1, s, n);
    seal_tag(key, count, s, n, s + n);
}

/* The opposite, "n" includes the tag.  Returns 0 when it is not authentic. */
    static int
unseal(const unsigned char *key, unsigned long long count, unsigned char *s,
        size_t n)
{
    unsigned char tag[TAG_BYTES];
    unsigned diff = 0;
    int i;

    if (n < TAG_BYTES)
        return 0;
    n -= TAG_BYTES;
    seal_tag(key, count, s, n, tag);
    for (i = 0; i < TAG_BYTES; ++i)
        diff |= (unsigned)(tag[i] ^ s[n + i]);
    if (diff != 0)
        return 0;
    chacha_xor(key, count, 1, s, n);
    return 1;
}

/* SHA-1, only for the answer that opens a WebSocket. */
    static void
sha1(const unsigned char *s, size_t n, unsigned char *out)
{
    uint32_t h[5] = {0x67452301, 0xefcdab89, 0x98badcfe, 0x10325476,
                                                                0xc3d2e1f0};
    size_t done, i, all = (n + 9 + 63) / 64 * 64;

    for (done = 0; done < all; done += 64)
    {
        uint32_t w[80], a = h[0], b = h[1], c = h[2], d = h[3], e = h[4];

        for (i = 0; i < 64; ++i)
        {
            size_t at = done + i;
            uint32_t v = at < n ? s[at] : at == n ? 0x80
                : at >= all - 8
                    ? (uint32_t)((uint64_t)n * 8 >> (all - 1 - at) * 8) & 0xff
                : 0;

            w[i / 4] = (i % 4 == 0 ? 0 : w[i / 4]) << 8 | v;
        }
        for (i = 16; i < 80; ++i)
            w[i] = ROTL(w[i - 3] ^ w[i - 8] ^ w[i - 14] ^ w[i - 16], 1);
        for (i = 0; i < 80; ++i)
        {
            uint32_t f = i < 20 ? ((b & c) | (~b & d)) + 0x5a827999
                : i < 40 ? (b ^ c ^ d) + 0x6ed9eba1
                : i < 60 ? ((b & c) | (b & d) | (c & d)) + 0x8f1bbcdc
                : (b ^ c ^ d) + 0xca62c1d6;
            uint32_t t = ROTL(a, 5) + f + e + w[i];

            e = d;
            d = c;
            c = ROTL(b, 30);
            b = a;
            a = t;
        }
        h[0] += a;
        h[1] += b;
        h[2] += c;
        h[3] += d;
        h[4] += e;
    }
    for (i = 0; i < 20; ++i)
        out[i] = (unsigned char)(h[i / 4] >> (24 - i % 4 * 8));
}

/* "url" leaves out "=" and uses the characters that need no quoting. */
    static void
base64(const unsigned char *s, size_t n, char *out, int url)
{
    static const char digits[] = "ABCDEFGHIJKLMNOPQRSTUVWXYZ"
                                    "abcdefghijklmnopqrstuvwxyz0123456789";
    size_t i, k;

    for (i = 0; i < n; i += 3)
    {
        size_t part = n - i < 3 ? n - i : 3;
        uint32_t v = (uint32_t)s[i] << 16
                            | (part > 1 ? (uint32_t)s[i + 1] << 8 : 0)
                            | (part > 2 ? (uint32_t)s[i + 2] : 0);

        for (k = 0; k < 4; ++k)
        {
            unsigned d = v >> (18 - k * 6) & 63;

            if (k <= part)
                *out++ = d < 62 ? digits[d]
                            : d == 62 ? (url ? '-' : '+') : (url ? '_' : '/');
            else if (!url)
                *out++ = '=';
        }
    }
    *out = '\0';
}

/*
 * State {{{1
 */

/* The agent of a session: what its helper sends. */
typedef struct
{
    int         fd;                 /* of the helper, -1 when it is gone */
    int         id;                 /* the session */
    unsigned    epoch;              /* another number for each connection */
    unsigned    seq;                /* of the last frame */
    int         left;               /* lines of the frame that still come */
    int         building;
    char        **line;             /* line i is at i % SV_LINES */
    unsigned    *changed;           /* the frame that changed it */
    int         origin;             /* the first line there is */
    int         total;              /* one past the last */
    int         rows, cols;         /* of the screen, the last lines */
    int         flags;
    int         cur_row, cur_col, cur_on;
    int         pid;                /* of the agent */
    char        cmd[1024];          /* what started it */
    buf_T       in;
    buf_T       out;
} agent_T;

enum {
    CN_FREE = 0,
    CN_HTTP,                        /* a request comes */
    CN_NONCE,                       /* a WebSocket, its random number comes */
    CN_LOGIN,                       /* its first message shows the key */
    CN_OPEN,
    CN_CLOSING                      /* close when everything is sent */
};

/* A connection from the network. */
typedef struct
{
    int         fd;
    int         state;
    long long   since;
    long long   heard;
    buf_T       in;
    buf_T       out;
    buf_T       part;               /* a message in several frames */
    unsigned char key_in[32];
    unsigned char key_out[32];
    unsigned long long count_in;
    unsigned long long count_out;
    int         need_table;
    int         view;               /* the session it shows, 0 for none */
    unsigned    epoch;              /* what it has of that one: */
    unsigned    seq;
    int         from;
    int         more;               /* and wants the lines from here as well */
} conn_T;

/* A child that reads the agents and skills there are. */
typedef struct
{
    int         fd;
    int         conn;               /* who asked */
    long long   since;              /* and when that connected */
    buf_T       got;
} scan_T;

/* A row of the table of the parent. */
typedef struct
{
    int         id;
    int         agent;              /* 0: there is none, 2: it works */
    char        worktree[PATH_MAX];
    char        *text;
} row_T;

static agent_T  agents[SV_SESS];
static conn_T   conns[SV_CONN];
static scan_T   scans[SV_SCANS];
static row_T    table[SV_SESS];
static int      table_n;
static row_T    coming[SV_SESS];    /* while a new table is read */
static int      coming_n;
static int      in_table;

static int      parent_fd = -1;
static buf_T    parent_in;
static buf_T    parent_out;
static int      net_fd = -1;
static int      relay_fd = -1;
static int      check_fd = -1;
static int      net_port;
static struct in_addr lan;          /* the address in the link */
static char     relay_token[33];
static unsigned char link_key[32];
static char     link_text[KEY_BYTES * 2];
static buf_T    page;               /* the whole answer to GET / */
static buf_T    msg;                /* the message being made */
static unsigned next_epoch;
static int      want_rows, want_cols;   /* of every agent, 0: not known yet */
static int      told_view = -1;
static int      told_devices = -1;
static int      stopping;
static const char *program;         /* aVim itself, it knows the colors */

static void conn_close(conn_T *c);

#define FOR_AGENTS(a) for ((a) = agents; (a) < agents + SV_SESS; ++(a))
#define FOR_CONNS(c) for ((c) = conns; (c) < conns + SV_CONN; ++(c)) \
                                                if ((c)->state != CN_FREE)

    static agent_T *
agent_find(int id)
{
    agent_T *a;

    FOR_AGENTS(a)
        if (a->fd >= 0 && a->id == id && id > 0)
            return a;
    return NULL;
}

    static row_T *
row_find(int id)
{
    int i;

    for (i = 0; i < table_n; ++i)
        if (table[i].id == id)
            return &table[i];
    return NULL;
}

    static void
tables_changed(void)
{
    conn_T *c;

    FOR_CONNS(c)
        c->need_table = 1;
}

/* Say something to the parent, one line. */
    static void
tell(const char *fmt, ...)
{
    char text[1024];
    va_list ap;
    int n;

    va_start(ap, fmt);
    n = vsnprintf(text, sizeof text - 1, fmt, ap);
    va_end(ap);
    if (n < 0)
        return;
    if ((size_t)n > sizeof text - 2)
        n = sizeof text - 2;
    text[n++] = '\n';
    (void)buf_add(&parent_out, text, (size_t)n);
}

    static void
fail(const char *why)
{
    tell("FAIL %s", why);
    stopping = 1;
}

/*
 * The network {{{1
 */

/* Interfaces that other devices in the local network are not behind. */
    static int
if_is_virtual(const char *name)
{
    static const char *const names[] = {
        "docker", "br-", "veth", "virbr", "vmnet", "vboxnet", "bridge",
        "lxc", "lxd", "podman", "cni", "flannel", "utun", "awdl", "llw", NULL
    };
    int i;

    for (i = 0; names[i] != NULL; ++i)
        if (strncmp(name, names[i], strlen(names[i])) == 0)
            return 1;
    return 0;
}

    static int
if_is_lan(const struct ifaddrs *i)
{
    return i->ifa_addr != NULL && i->ifa_addr->sa_family == AF_INET
        && i->ifa_netmask != NULL && (i->ifa_flags & IFF_UP) != 0
        && (i->ifa_flags & (IFF_LOOPBACK | IFF_POINTOPOINT)) == 0;
}

/* The address of this computer in the local network.  The one with the route
 * to the rest of the world goes first.  Returns 0 when there is none. */
    static int
lan_address(struct in_addr *out)
{
    struct ifaddrs *all, *i;
    struct sockaddr_in to, me;
    socklen_t len = sizeof me;
    int fd, best = 0;

    memset(&me, 0, sizeof me);
    fd = socket(AF_INET, SOCK_DGRAM, 0);
    if (fd >= 0)
    {
        /* This sends nothing, it only looks up the route. */
        memset(&to, 0, sizeof to);
        to.sin_family = AF_INET;
        to.sin_port = htons(9);
        to.sin_addr.s_addr = htonl(0xc0000201);     /* 192.0.2.1 */
        if (connect(fd, (struct sockaddr *)&to, sizeof to) != 0
                || getsockname(fd, (struct sockaddr *)&me, &len) != 0)
            me.sin_addr.s_addr = 0;
        close(fd);
    }
    if (getifaddrs(&all) != 0)
        return 0;
    for (i = all; i != NULL; i = i->ifa_next)
    {
        struct in_addr a;
        int score = 1;

        if (!if_is_lan(i))
            continue;
        a = ((struct sockaddr_in *)(void *)i->ifa_addr)->sin_addr;
        if (a.s_addr == me.sin_addr.s_addr)
            score += 4;
        if (!if_is_virtual(i->ifa_name))
            score += 2;
        if (score > best)
        {
            best = score;
            *out = a;
        }
    }
    freeifaddrs(all);
    return best > 0;
}

/* Only devices in the local network are talked to. */
    static int
peer_is_local(const struct sockaddr_in *peer)
{
    struct ifaddrs *all, *i;
    uint32_t a = peer->sin_addr.s_addr;
    int ok = 0;

    if (ntohl(a) >> 24 == 127)
        return 1;
    if (getifaddrs(&all) != 0)
        return 0;
    for (i = all; i != NULL && !ok; i = i->ifa_next)
        if (if_is_lan(i))
        {
            uint32_t mask = ((struct sockaddr_in *)(void *)i->ifa_netmask)
                                                        ->sin_addr.s_addr;
            uint32_t mine = ((struct sockaddr_in *)(void *)i->ifa_addr)
                                                        ->sin_addr.s_addr;

            ok = (a & mask) == (mine & mask);
        }
    freeifaddrs(all);
    return ok;
}

    static int
open_port(uint32_t address, int port)
{
    struct sockaddr_in addr;
    int on = 1;
    int fd = socket(AF_INET, SOCK_STREAM, 0);

    if (fd < 0)
        return -1;
    fd_setup(fd);
    (void)setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &on, sizeof on);
    memset(&addr, 0, sizeof addr);
    addr.sin_family = AF_INET;
    addr.sin_addr.s_addr = htonl(address);
    addr.sin_port = htons((unsigned short)port);
    if (bind(fd, (struct sockaddr *)&addr, sizeof addr) != 0
                                                    || listen(fd, 32) != 0)
    {
        close(fd);
        return -1;
    }
    return fd;
}

    static int
port_of(int fd)
{
    struct sockaddr_in addr;
    socklen_t len = sizeof addr;

    if (getsockname(fd, (struct sockaddr *)&addr, &len) != 0)
        return 0;
    return ntohs(addr.sin_port);
}

/*
 * The page {{{1
 */
    static int
read_file(const char *path, buf_T *to, size_t max)
{
    int fd = open(path, O_RDONLY | O_CLOEXEC);
    ssize_t n = -1;

    if (fd < 0)
        return 0;
    while (to->len < max && buf_room(to, 16384))
    {
        n = read(fd, to->s + to->len, 16384);
        if (n < 0 && errno == EINTR)
            continue;
        if (n <= 0)
            break;
        to->len += (size_t)n;
    }
    close(fd);
    return n == 0;
}

/*
 * Put the page, its style and its script together: one request shows it all.
 * "{{nonce}}", "{{style}}" and "{{script}}" in the page are replaced.
 */
    static int
load_page(const char *dir)
{
    static const char *const names[] = {"index.html", "style.css", "app.js"};
    buf_T file[3], body;
    char path[PATH_MAX + 32], nonce[24];
    unsigned char raw[16];
    char *p, *end;
    int i, ok = random_bytes(raw, sizeof raw);

    memset(file, 0, sizeof file);
    memset(&body, 0, sizeof body);
    base64(raw, sizeof raw, nonce, 1);
    for (i = 0; i < 3; ++i)
    {
        snprintf(path, sizeof path, "%s/%s", dir, names[i]);
        ok = ok && read_file(path, &file[i], 4 * 1024 * 1024);
    }
    if (ok)
    {
        p = file[0].s;
        end = p + file[0].len;
        while (ok && p < end)
        {
            char *mark = memmem(p, (size_t)(end - p), "{{", 2);

            if (mark == NULL)
                mark = end;
            ok = buf_add(&body, p, (size_t)(mark - p));
            p = mark;
            if (p == end)
                break;
            if (end - p >= 9 && memcmp(p, "{{nonce}}", 9) == 0)
            {
                ok = ok && buf_add(&body, nonce, strlen(nonce));
                p += 9;
            }
            else if (end - p >= 9 && memcmp(p, "{{style}}", 9) == 0)
            {
                ok = ok && buf_add(&body, file[1].s, file[1].len);
                p += 9;
            }
            else if (end - p >= 10 && memcmp(p, "{{script}}", 10) == 0)
            {
                ok = ok && buf_add(&body, file[2].s, file[2].len);
                p += 10;
            }
            else
            {
                ok = ok && buf_add(&body, p, 2);
                p += 2;
            }
        }
    }
    if (ok)
        ok = buf_fmt(&page, "HTTP/1.1 200 OK\r\n"
                "Content-Type: text/html; charset=utf-8\r\n"
                "Content-Length: %lu\r\n"
                "Cache-Control: no-store\r\n"
                "Connection: close\r\n"
                "Referrer-Policy: no-referrer\r\n"
                "X-Content-Type-Options: nosniff\r\n",
                (unsigned long)body.len)
            && buf_fmt(&page,
                "Content-Security-Policy: default-src 'none'; "
                "script-src 'nonce-%s'; style-src 'nonce-%s'; "
                "img-src data:; connect-src ws:; base-uri 'none'; "
                "form-action 'none'; frame-ancestors 'none'\r\n\r\n",
                nonce, nonce)
            && buf_add(&page, body.s, body.len);
    for (i = 0; i < 3; ++i)
        buf_free(&file[i]);
    buf_free(&body);
    return ok;
}

/*
 * Messages to a browser {{{1
 *
 * A message is text.  The first character says what it is:
 *   T    the sessions, a row for each
 *   F    lines of a screen that changed
 *   I    the agents and skills of a session
 *   S    what became of a message for an agent
 *   N    the number of the session that was asked for
 *   E    something went wrong
 *   X    the server stops
 *   P    the answer to PING
 */
    static void
msg_start(const char *head)
{
    msg.off = msg.len = 0;
    (void)buf_add(&msg, head, strlen(head));
}

/* Encrypt "msg" and add it to what "c" is sent. */
    static void
msg_send(conn_T *c)
{
    unsigned char head[10];
    size_t n = msg.len + TAG_BYTES, h;

    if (c->state != CN_OPEN && c->state != CN_LOGIN)
        return;
    head[0] = 0x82;
    if (n < 126)
    {
        head[1] = (unsigned char)n;
        h = 2;
    }
    else if (n < 65536)
    {
        head[1] = 126;
        head[2] = (unsigned char)(n >> 8);
        head[3] = (unsigned char)n;
        h = 4;
    }
    else
    {
        int i;

        head[1] = 127;
        for (i = 0; i < 8; ++i)
            head[2 + i] = (unsigned char)((uint64_t)n >> (56 - i * 8));
        h = 10;
    }
    if (!buf_room(&c->out, h + n))
    {
        conn_close(c);
        return;
    }
    (void)buf_add(&c->out, head, h);
    memcpy(c->out.s + c->out.len, msg.s, msg.len);
    seal(c->key_out, c->count_out++,
                        (unsigned char *)c->out.s + c->out.len, msg.len);
    c->out.len += n;
}

    static void
send_text(conn_T *c, const char *text)
{
    msg_start(text);
    msg_send(c);
}

    static void
send_all(const char *text)
{
    conn_T *c;

    FOR_CONNS(c)
        if (c->state == CN_OPEN)
            send_text(c, text);
}

/* The name of the program in "cmd", without its directory. */
    static void
cmd_name(const char *cmd, char *out, size_t size)
{
    const char *end, *p;
    size_t n;

    while (*cmd == ' ')
        ++cmd;
    end = cmd + strcspn(cmd, " \t;|&<>()'\"");
    for (p = end; p > cmd && p[-1] != '/'; --p)
        ;
    n = (size_t)(end - p) < size - 1 ? (size_t)(end - p) : size - 1;
    memcpy(out, p, n);
    out[n] = '\0';
}

    static void
send_table(conn_T *c)
{
    char host[256], name[64];
    int i;

    c->need_table = 0;
    if (gethostname(host, sizeof host) != 0)
        host[0] = '\0';
    host[sizeof host - 1] = '\0';
    host[strcspn(host, ".\n")] = '\0';
    msg_start("T ");
    (void)buf_fmt(&msg, "%s\n", host);
    for (i = 0; i < table_n; ++i)
    {
        agent_T *a = agent_find(table[i].id);

        name[0] = '\0';
        if (a != NULL)
            cmd_name(a->cmd, name, sizeof name);
        (void)buf_add(&msg, table[i].text, strlen(table[i].text));
        (void)buf_fmt(&msg, "\t%s\n", name);
    }
    msg_send(c);
}

/* Whether the browser does not have the last of what it shows. */
    static int
view_is_old(const conn_T *c, const agent_T *a)
{
    return a != NULL && a->seq > 0 && !a->building
        && (c->epoch != a->epoch || c->seq != a->seq || c->more < c->from);
}

    static void
send_view(conn_T *c, agent_T *a)
{
    int all = c->epoch != a->epoch;
    int tail = a->total - a->rows - SV_TAIL;
    int i, from, had = c->from;

    if (tail < a->origin)
        tail = a->origin;
    from = all ? tail : c->more < had ? c->more : had;
    if (from < a->origin)
        from = a->origin;
    /* The thread became shorter than where this browser starts. */
    if (from > tail)
        from = tail;
    msg_start("F ");
    (void)buf_fmt(&msg, "%d %u %u %d %d %d %d %d %d %d %d %d\n", a->id,
            a->epoch, a->seq, a->origin, a->total, a->rows, a->cols, a->flags,
            a->cur_row, a->cur_col, a->cur_on, from);
    for (i = from; i < a->total; ++i)
    {
        const char *s;

        if (!all && i >= had && a->changed[i % SV_LINES] <= c->seq)
            continue;
        s = a->line[i % SV_LINES];
        (void)buf_fmt(&msg, "%d ", i);
        if (s != NULL)
            (void)buf_add(&msg, s, strlen(s));
        (void)buf_add(&msg, "\n", 1);
    }
    c->epoch = a->epoch;
    c->seq = a->seq;
    c->from = c->more = from;
    msg_send(c);
}

/*
 * The agents {{{1
 */
    static void
agent_send(agent_T *a, const char *word, const char *s, size_t n)
{
    (void)buf_fmt(&a->out, "%s %lu\n", word, (unsigned long)n);
    (void)buf_add(&a->out, s, n);
}

    static void
agent_size(agent_T *a)
{
    if (want_rows > 0)
        (void)buf_fmt(&a->out, "SIZE %d %d\n", want_rows, want_cols);
}

    static void
agent_close(agent_T *a)
{
    int i;

    if (a->fd < 0)
        return;
    close(a->fd);
    a->fd = -1;
    a->id = 0;
    buf_free(&a->in);
    buf_free(&a->out);
    if (a->line != NULL)
        for (i = 0; i < SV_LINES; ++i)
            free(a->line[i]);
    free(a->line);
    free(a->changed);
    a->line = NULL;
    a->changed = NULL;
    tables_changed();
}

/* One line of a frame: its number and its text. */
    static void
agent_line(agent_T *a, char *s)
{
    char *text = strchr(s, ' ');
    int i = atoi(s);
    char **to;
    size_t n;

    --a->left;
    if (text == NULL || i < a->origin || i >= a->total)
        return;
    ++text;
    to = &a->line[i % SV_LINES];
    n = strlen(text) + 1;
    free(*to);
    *to = malloc(n);
    if (*to != NULL)
        memcpy(*to, text, n);
    a->changed[i % SV_LINES] = a->seq;
}

/* A line from a helper.  Returns 0 when it cannot be right. */
    static int
agent_word(agent_T *a, char *s)
{
    if (a->left > 0)
    {
        agent_line(a, s);
        return 1;
    }
    if (strncmp(s, "FRAME ", 6) == 0)
    {
        int n = 0;

        if (sscanf(s + 6, "%d %d %d %d %d %d %d %d %d", &a->origin, &a->total,
                    &a->rows, &a->cols, &a->flags, &a->cur_row, &a->cur_col,
                    &a->cur_on, &n) != 9
                || a->origin < 0 || a->total < a->origin || a->rows < 0
                || a->total - a->origin > SV_LINES
                || n < 0 || n > SV_LINES)
            return 0;
        ++a->seq;
        a->left = n;
        a->building = 1;
    }
    else if (strcmp(s, "END") == 0)
        a->building = 0;
    else if (strncmp(s, "PID ", 4) == 0)
        a->pid = atoi(s + 4);
    else if (strncmp(s, "CMD ", 4) == 0)
    {
        snprintf(a->cmd, sizeof a->cmd, "%s", s + 4);
        tables_changed();
    }
    else if (strncmp(s, "SAID ", 5) == 0 || strncmp(s, "RESTARTED ", 10) == 0)
    {
        conn_T *c;
        char text[64];

        if (s[0] == 'S')
            snprintf(text, sizeof text, "S %d %d", a->id, atoi(s + 5));
        else
            snprintf(text, sizeof text, "S %d %s", a->id,
                                atoi(s + 10) ? "loaded" : "notloaded");
        FOR_CONNS(c)
            if (c->state == CN_OPEN && c->view == a->id)
                send_text(c, text);
    }
    return 1;
}

/* The first line of a helper: who it is. */
    static int
agent_hello(agent_T *a, const char *s)
{
    char token[40];
    agent_T *old;
    int id = 0;
    unsigned diff = 0;
    size_t i;

    if (sscanf(s, "HELLO %39s %d", token, &id) != 2
            || strlen(token) != strlen(relay_token) || id <= 0)
        return 0;
    for (i = 0; relay_token[i] != '\0'; ++i)
        diff |= (unsigned)(token[i] ^ relay_token[i]);
    if (diff != 0)
        return 0;
    old = agent_find(id);
    if (old != NULL)
        agent_close(old);
    a->line = calloc(SV_LINES, sizeof *a->line);
    a->changed = calloc(SV_LINES, sizeof *a->changed);
    if (a->line == NULL || a->changed == NULL)
        return 0;
    a->id = id;
    a->epoch = ++next_epoch;
    agent_size(a);
    tables_changed();
    return 1;
}

/* Read from a helper.  Returns 0 when it is gone. */
    static int
agent_read(agent_T *a)
{
    int turns;

    /* Another one may have something to say too. */
    for (turns = 0; turns < 16; ++turns)
    {
        ssize_t n;
        size_t seen = a->in.len - a->in.off;
        char *nl;

        if (!buf_room(&a->in, 65536))
            return 0;
        n = recv(a->fd, a->in.s + a->in.len, 65536, 0);
        if (n < 0 && errno == EINTR)
            continue;
        if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK))
            return 1;
        if (n <= 0)
            return 0;
        a->in.len += (size_t)n;
        while ((nl = memchr(a->in.s + a->in.off + seen, '\n',
                                a->in.len - a->in.off - seen)) != NULL)
        {
            char *s = a->in.s + a->in.off;
            int ok;

            *nl = '\0';
            a->in.off = (size_t)(nl + 1 - a->in.s);
            seen = 0;
            ok = a->id == 0 ? agent_hello(a, s) : agent_word(a, s);
            if (!ok)
                return 0;
        }
        if (a->in.len - a->in.off > SV_MESSAGE
                            || (a->id == 0 && a->in.len - a->in.off > 256))
            return 0;
        if (n < 65536)
            return 1;
    }
    return 1;
}

    static void
agent_accept(void)
{
    int fd;

    while ((fd = accept(relay_fd, NULL, NULL)) >= 0)
    {
        agent_T *a;

        FOR_AGENTS(a)
            if (a->fd < 0)
                break;
        if (a == agents + SV_SESS)
        {
            close(fd);
            continue;
        }
        fd_setup(fd);
        memset(a, 0, sizeof *a);
        a->fd = fd;
    }
}

/*
 * The agents and skills of a session {{{1
 *
 * Read by a child, so that a slow disk does not keep anybody waiting.  Each
 * is a line: "A" or "S", its name and what it says about itself.
 */

/* Print the "name" and "description" of the file "path". */
    static void
scan_file(int kind, const char *path, const char *name, const char *prefix)
{
    FILE *fd = fopen(path, "r");
    char line[1024], title[256], text[200];
    int n = 0, in_text = 0;
    char *p;

    if (fd == NULL)
        return;
    snprintf(title, sizeof title, "%s", name);
    text[0] = '\0';
    while (fgets(line, sizeof line, fd) != NULL && ++n < 60)
    {
        line[strcspn(line, "\r\n")] = '\0';
        for (p = line; *p != '\0'; ++p)
            if ((unsigned char)*p < ' ')
                *p = ' ';
        if (n == 1 && strcmp(line, "---") != 0)
            break;
        if (n > 1 && strcmp(line, "---") == 0)
            break;
        if (in_text && line[0] == ' ' && text[0] == '\0')
            snprintf(text, sizeof text, "%.190s", line + strspn(line, " "));
        in_text = 0;
        if (strncmp(line, "name:", 5) == 0)
        {
            p = line + 5 + strspn(line + 5, " \"'");
            p[strcspn(p, "\"'")] = '\0';
            if (*p != '\0')
                snprintf(title, sizeof title, "%.250s", p);
        }
        else if (strncmp(line, "description:", 12) == 0)
        {
            p = line + 12 + strspn(line + 12, " \"'");
            if (*p == '\0' || *p == '>' || *p == '|')
                in_text = 1;
            else
                snprintf(text, sizeof text, "%.190s", p);
        }
    }
    fclose(fd);
    /* It may have been cut in the middle of a character. */
    for (p = text + strlen(text); p > text && ((unsigned char)p[-1] & 0xc0)
                                                                == 0x80; )
        --p;
    if (p > text && ((unsigned char)p[-1] & 0xc0) == 0xc0)
    {
        unsigned char lead = (unsigned char)p[-1];
        size_t want = lead >= 0xf0 ? 3 : lead >= 0xe0 ? 2 : 1;

        if (strlen(p) < want)
            p[-1] = '\0';
    }
    for (p = title + strlen(title); p > title && p[-1] == ' '; )
        *--p = '\0';
    printf("%c\t%s%s\t%s\n", kind, prefix, title, text);
}

/* The files "*.md" in "dir", or "<name>/SKILL.md" when "file" is given. */
    static void
scan_dir(int kind, const char *base, const char *dir, const char *file,
        const char *prefix)
{
    char path[PATH_MAX * 2];
    DIR *d;
    struct dirent *e;

    snprintf(path, sizeof path, "%s/%s", base, dir);
    d = opendir(path);
    if (d == NULL)
        return;
    while ((e = readdir(d)) != NULL)
    {
        char name[256];
        size_t n = strlen(e->d_name);

        if (e->d_name[0] == '.' || n >= sizeof name)
            continue;
        strcpy(name, e->d_name);
        if (file != NULL)
            snprintf(path, sizeof path, "%s/%s/%s/%s", base, dir, name, file);
        else
        {
            if (n < 4 || strcmp(name + n - 3, ".md") != 0)
                continue;
            snprintf(path, sizeof path, "%s/%s/%s", base, dir, name);
            name[n - 3] = '\0';
            if (n > 9 && strcmp(name + n - 9, ".agent") == 0)
                name[n - 9] = '\0';
        }
        if (access(path, R_OK) == 0)
            scan_file(kind, path, name, prefix);
    }
    closedir(d);
}

/* What the installed plugins of Claude add. */
    static void
scan_plugins(const char *claude)
{
    char path[PATH_MAX + 64];
    buf_T b;
    char prefix[128] = "";
    char *p;

    memset(&b, 0, sizeof b);
    snprintf(path, sizeof path, "%s/plugins/installed_plugins.json", claude);
    if (!read_file(path, &b, 1024 * 1024) || !buf_add(&b, "", 1))
    {
        buf_free(&b);
        return;
    }
    /* "name@market": [ { "installPath": "directory" } ] */
    for (p = strchr(b.s, '"'); p != NULL; p = strchr(p, '"'))
    {
        char *end = strchr(++p, '"');

        if (end == NULL)
            break;
        *end = '\0';
        if (strchr(p, '@') != NULL && strchr(p, '/') == NULL)
            snprintf(prefix, sizeof prefix, "%.*s:", (int)strcspn(p, "@"), p);
        else if (strcmp(p, "installPath") == 0
                                    && (p = strchr(end + 1, '"')) != NULL)
        {
            end = strchr(++p, '"');
            if (end == NULL)
                break;
            *end = '\0';
            scan_dir('S', p, "skills", "SKILL.md", prefix);
            scan_dir('S', p, "commands", NULL, prefix);
            scan_dir('A', p, "agents", NULL, prefix);
        }
        p = end + 1;
    }
    buf_free(&b);
}

/* The directory of the settings of Claude. */
    static void
claude_dir(char *out, size_t size)
{
    const char *home = getenv("HOME");
    const char *own = getenv("CLAUDE_CONFIG_DIR");

    if (own != NULL && *own != '\0')
        snprintf(out, size, "%s", own);
    else
        snprintf(out, size, "%s/.claude", home != NULL ? home : "");
}

    static void
scan_run(const char *name, const char *worktree)
{
    const char *home = getenv("HOME");
    char dir[PATH_MAX];

    if (home == NULL)
        home = "";
    if (strcmp(name, "claude") == 0)
    {
        claude_dir(dir, sizeof dir);
        scan_dir('A', worktree, ".claude/agents", NULL, "");
        scan_dir('A', dir, "agents", NULL, "");
        scan_dir('S', worktree, ".claude/skills", "SKILL.md", "");
        scan_dir('S', worktree, ".claude/commands", NULL, "");
        scan_dir('S', dir, "skills", "SKILL.md", "");
        scan_dir('S', dir, "commands", NULL, "");
        scan_plugins(dir);
    }
    else if (strcmp(name, "copilot") == 0)
    {
        scan_dir('S', worktree, ".github/skills", "SKILL.md", "");
        scan_dir('S', worktree, ".claude/skills", "SKILL.md", "");
        scan_dir('S', home, ".copilot/skills", "SKILL.md", "");
    }
    fflush(stdout);
}

/*
 * Start a process that looks something up for "c", this one never waits for a
 * disk or for git.  What it writes is sent after "head".  Returns 0 in the new
 * process, where stdout goes there.  When it fails only "head" is sent.
 */
    static int
scan_fork(conn_T *c, const char *head)
{
    int p[2], i;
    pid_t pid;

    for (i = 0; i < SV_SCANS && scans[i].fd >= 0; ++i)
        ;
    if (i == SV_SCANS || pipe(p) != 0)
    {
        send_text(c, head);
        return 1;
    }
    pid = fork();
    if (pid == 0)
    {
        (void)dup2(p[1], 1);
        close(p[0]);
        if (p[1] != 1)
            close(p[1]);
        return 0;
    }
    close(p[1]);
    if (pid < 0)
    {
        close(p[0]);
        send_text(c, head);
        return 1;
    }
    fd_setup(p[0]);
    scans[i].fd = p[0];
    scans[i].conn = (int)(c - conns);
    scans[i].since = c->since;
    (void)buf_add(&scans[i].got, head, strlen(head));
    return 1;
}

    static void
scan_start(conn_T *c, int id)
{
    agent_T *a = agent_find(id);
    row_T *r = row_find(id);
    char name[64], head[32];

    if (a == NULL || r == NULL)
    {
        send_text(c, "I 0\n");
        return;
    }
    cmd_name(a->cmd, name, sizeof name);
    snprintf(head, sizeof head, "I %d\n", id);
    if (scan_fork(c, head) == 0)
    {
        scan_run(name, r->worktree);
        _exit(0);
    }
}

    static void
scan_read(scan_T *s)
{
    for (;;)
    {
        ssize_t n;
        conn_T *c = &conns[s->conn];

        if (!buf_room(&s->got, 4096))
            n = 0;
        else
            n = read(s->fd, s->got.s + s->got.len, 4096);
        if (n < 0 && errno == EINTR)
            continue;
        if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK))
            return;
        if (n > 0 && s->got.len < SV_MESSAGE)
        {
            s->got.len += (size_t)n;
            continue;
        }
        close(s->fd);
        s->fd = -1;
        if (c->state == CN_OPEN && c->since == s->since)
        {
            msg_start("");
            (void)buf_add(&msg, s->got.s, s->got.len);
            msg_send(c);
        }
        buf_free(&s->got);
        return;
    }
}

/*
 * The changes and the files of a session, to look at {{{1
 *
 * All of this runs in a process of its own, see scan_fork().  Nothing is ever
 * written, and nothing outside of the directory of the session is read.
 */

/*
 * Run git with the arguments "args" in the current directory and add what it
 * writes to "out", not more than "max" bytes.  Returns 0 when it fails.
 */
    static int
git_run(const char *const *args, buf_T *out, size_t max)
{
    const char *argv[24] = {"git", "--no-optional-locks",
                        "--literal-pathspecs", "-c", "core.quotepath=false"};
    size_t start = out->len;
    int p[2], i, status = -1;
    ssize_t n;
    pid_t pid;

    for (i = 5; i < 23 && *args != NULL; ++i)
        argv[i] = *args++;
    argv[i] = NULL;
    if (pipe(p) != 0)
        return 0;
    pid = fork();
    if (pid == 0)
    {
        int null = open("/dev/null", O_RDWR);

        signal(SIGPIPE, SIG_DFL);
        (void)dup2(p[1], 1);
        (void)dup2(null, 2);
        close(p[0]);
        if (p[1] > 2)
            close(p[1]);
        /* It stays for the program that is started here. */
        alarm(20);
        execvp("git", (char *const *)argv);
        _exit(127);
    }
    close(p[1]);
    while (pid > 0 && out->len - start < max && buf_room(out, 65536))
    {
        size_t room = max - (out->len - start);

        n = read(p[0], out->s + out->len, room < 65536 ? room : 65536);
        if (n < 0 && errno == EINTR)
            continue;
        if (n <= 0)
            break;
        out->len += (size_t)n;
    }
    close(p[0]);
    if (pid < 0)
        return 0;
    while (waitpid(pid, &status, 0) < 0 && errno == EINTR)
        ;
    /* When it had more to say it was stopped. */
    return out->len - start >= max
                            || (WIFEXITED(status) && WEXITSTATUS(status) == 0);
}

/* Prepare the process.  Returns 0 when "dir" is not there. */
    static int
look_start(const char *dir)
{
    signal(SIGCHLD, SIG_DFL);
    alarm(60);
    return chdir(dir) == 0;
}

/* Go to the top of the repository, the paths of git start there. */
    static int
look_top(void)
{
    static const char *const args[] = {"rev-parse", "--show-toplevel", NULL};
    buf_T b;
    int ok;

    memset(&b, 0, sizeof b);
    ok = git_run(args, &b, PATH_MAX) && b.len > 1 && b.s[b.len - 1] == '\n';
    if (ok)
    {
        b.s[b.len - 1] = '\0';
        ok = chdir(b.s) == 0;
    }
    buf_free(&b);
    return ok;
}

/* True for a path that stays below the current directory by its looks, and
 * that is not in the directory of git.  "" is the directory itself. */
    static int
look_path_ok(const char *path)
{
    const char *p;

    for (p = path; *p != '\0'; ++p)
        if ((unsigned char)*p < ' ')
            return 0;
    p = path;
    while (*p != '\0')
    {
        size_t n = strcspn(p, "/");

        if (n == 0 || (n == 1 && p[0] == '.')
                || (n == 2 && p[0] == '.' && p[1] == '.')
                || (n == 4 && strncasecmp(p, ".git", 4) == 0))
            return 0;
        p += n;
        if (*p == '/' && *++p == '\0')
            return 0;
    }
    return 1;
}

/*
 * Get the real path of "path", below the current directory.  Returns 1 when it
 * is there, 0 when it does not exist and -1 when a link leads somewhere else.
 */
    static int
look_real(const char *path, char *real)
{
    char top[PATH_MAX];
    size_t n;

    if (realpath(".", top) == NULL)
        return -1;
    if (realpath(*path != '\0' ? path : ".", real) == NULL)
        return errno == ENOENT || errno == ENOTDIR ? 0 : -1;
    n = strlen(top);
    if (n == 1)                     /* the root directory */
        n = 0;
    if (strncmp(real, top, n) != 0 || (real[n] != '/' && real[n] != '\0'))
        return -1;
    return real[n] == '\0' || look_path_ok(real + n + 1) ? 1 : -1;
}

/* The changed files: ">" and where the session is in its repository, what "git
 * status" writes, "=", and the counts.  A NUL ends each.  "." is the last one,
 * "!" when there is no repository. */
    static void
look_diff(const char *worktree)
{
    static const char *const prefix[] = {"rev-parse", "--show-prefix", NULL};
    static const char *const status[] = {"status", "--porcelain=v1", "-z",
                        "--untracked-files=all", "--no-renames", NULL};
    static const char *const counts[] = {"diff", "HEAD", "--numstat", "-z",
                        "--no-renames", "--no-ext-diff", NULL};
    buf_T b;

    memset(&b, 0, sizeof b);
    (void)buf_add(&b, ">", 1);
    if (!look_start(worktree) || !git_run(prefix, &b, PATH_MAX)
                                || b.s[b.len - 1] != '\n' || !look_top())
    {
        b.len = 0;
        (void)buf_add(&b, "!", 2);
    }
    else if (b.s[b.len - 1] = '\0', !git_run(status, &b, SV_MESSAGE))
    {
        b.len = 0;
        (void)buf_add(&b, "!", 2);
    }
    else
    {
        (void)buf_add(&b, "=", 2);
        /* Fails without a commit, then there are no counts. */
        (void)git_run(counts, &b, SV_MESSAGE);
        (void)buf_add(&b, ".", 2);
    }
    (void)fwrite(b.s, 1, b.len, stdout);
    fflush(stdout);
}

/* What is in directory "path": "d" or "f" and the name, with a NUL. */
    static void
look_dir(const char *worktree, const char *path)
{
    char real[PATH_MAX];
    DIR *d = NULL;
    struct dirent *e;

    if (look_start(worktree) && look_path_ok(path)
                                                && look_real(path, real) == 1)
        d = opendir(real);
    if (d == NULL)
    {
        (void)fwrite("!", 1, 2, stdout);
        fflush(stdout);
        return;
    }
    while ((e = readdir(d)) != NULL)
    {
        struct stat st;
        int is_dir;

        if (strcmp(e->d_name, ".") == 0 || strcmp(e->d_name, "..") == 0)
            continue;
        is_dir = fstatat(dirfd(d), e->d_name, &st, 0) == 0
                                                        && S_ISDIR(st.st_mode);
        if (is_dir && strcasecmp(e->d_name, ".git") == 0)
            continue;
        (void)fputc(is_dir ? 'd' : 'f', stdout);
        (void)fwrite(e->d_name, 1, strlen(e->d_name) + 1, stdout);
    }
    closedir(d);
    (void)fwrite(".", 1, 2, stdout);
    fflush(stdout);
}

/* Write "what", with a "+" when there is more than what follows, and the text.
 * It is cut after a whole line. */
    static void
look_put(const char *what, const char *s, size_t n, int more)
{
    if (more)
    {
        size_t u = n;

        while (u > 0 && s[u - 1] != '\n')
            --u;
        if (u > 0)
            n = u;
    }
    printf("%s%s\n", what, more ? "+" : "");
    (void)fwrite(s, 1, n, stdout);
}

/*
 * The text of the file "path".  The first line tells what it is: "diff", all of
 * the file with its changes, "new", "same", or why there is none: "binary",
 * "large", "gone" or "no".  For "top" the path starts at the repository.
 */
    static void
look_file(const char *worktree, int top, const char *path)
{
    const char *diff[] = {"diff", "HEAD", "-U1000000", "--no-color",
            "--no-ext-diff", "--no-textconv", "--no-renames", "--", path, NULL};
    const char *state[] = {"status", "--porcelain=v1", "-z",
                "--untracked-files=all", "--no-renames", "--", path, NULL};
    char real[PATH_MAX];
    struct stat st;
    buf_T b;
    int fd = -1, found = -1;
    char *at = NULL;

    memset(&b, 0, sizeof b);
    if (look_start(worktree) && (!top || look_top()) && *path != '\0'
                                                        && look_path_ok(path))
        found = look_real(path, real);
    if (found > 0)
    {
        /* Not waiting for the other side of a pipe. */
        fd = open(real, O_RDONLY | O_NONBLOCK | O_NOFOLLOW);
        if (fd < 0 || fstat(fd, &st) != 0 || !S_ISREG(st.st_mode))
            found = -1;
        else if (st.st_size > 16 * 1024 * 1024)
        {
            look_put("large", "", 0, 0);
            fflush(stdout);
            return;
        }
    }
    if (found < 0)
    {
        look_put("no", "", 0, 0);
        fflush(stdout);
        return;
    }

    if (git_run(diff, &b, SV_FILE) && b.len > 0 && buf_add(&b, "", 1))
    {
        --b.len;
        at = strstr(b.s, "\n@@ ");
        if (at == NULL && strstr(b.s, "\nBinary files ") != NULL)
        {
            look_put("binary", "", 0, 0);
            fflush(stdout);
            return;
        }
    }
    if (at != NULL)
        look_put("diff", at + 1, b.len - (size_t)(at + 1 - b.s),
                                                            b.len >= SV_FILE);
    else if (found == 0)
        look_put("gone", "", 0, 0);
    else
    {
        int is_new;
        ssize_t n;

        b.len = 0;
        is_new = git_run(state, &b, 4096) && b.len > 2
                                            && (b.s[0] == '?' || b.s[0] == 'A');
        b.len = 0;
        while (b.len <= SV_FILE && buf_room(&b, 65536)
                        && (n = read(fd, b.s + b.len, 65536)) != 0)
        {
            if (n < 0 && errno != EINTR)
                break;
            if (n > 0)
                b.len += (size_t)n;
        }
        if (memchr(b.s, '\0', b.len < 8000 ? b.len : 8000) != NULL)
            look_put("binary", "", 0, 0);
        else
            look_put(is_new ? "new" : "same", b.s,
                    b.len > SV_FILE ? SV_FILE : b.len, b.len > SV_FILE);
    }
    fflush(stdout);
}

/*
 * The colors of the text of the file "path", see paint.vim.  aVim has the rules
 * for it.  It gets no terminal, no settings of the user and not much time.
 */
    static void
look_color(const char *worktree, int top, const char *path)
{
    const char *dir = getenv("AVIM_SERVER_DIR");
    char real[PATH_MAX], runtime[PATH_MAX], script[PATH_MAX + 16];
    const char *argv[] = {program, "-u", "NONE", "-i", "NONE", "-n", "-N",
                                                "-es", "-S", script, NULL};
    const char *end;
    struct stat st;
    int null;

    /* Three up from "autoload/avim/server". */
    end = dir != NULL ? strstr(dir, "/autoload/avim/server") : NULL;
    if (end == NULL || (size_t)(end - dir) >= sizeof runtime
            || strlen(dir) >= PATH_MAX || !look_start(worktree)
            || (top && !look_top()) || *path == '\0' || !look_path_ok(path)
            || look_real(path, real) != 1 || stat(real, &st) != 0
            || !S_ISREG(st.st_mode) || st.st_size > 16 * 1024 * 1024)
        return;
    memcpy(runtime, dir, (size_t)(end - dir));
    runtime[end - dir] = '\0';
    snprintf(script, sizeof script, "%s/paint.vim", dir);
    if (setenv("VIMRUNTIME", runtime, 1) != 0
            || setenv("AVIM_PAINT_FILE", real, 1) != 0
            || setenv("AVIM_PAINT_NAME", path, 1) != 0)
        return;
    null = open("/dev/null", O_RDWR);
    (void)dup2(null, 0);
    (void)dup2(null, 2);
    signal(SIGPIPE, SIG_DFL);
    /* The agents go first. */
    (void)setpriority(PRIO_PROCESS, 0, 10);
    alarm(12);
    execv(program, (char *const *)argv);
}

/* "DIFF id", "DIR id path", and "FILE" or "COLOR" with "id D|F path". */
    static void
look(conn_T *c, int what, const char *arg, size_t left)
{
    char head[PATH_MAX + 64];
    const char *path = "";
    int id = 0, used = 0, top = 0;
    row_T *r;

    if (strlen(arg) != left || left > PATH_MAX || strchr(arg, '\n') != NULL
                                    || sscanf(arg, "%d%n", &id, &used) < 1)
        return;
    if (what != 'D' && arg[used] == ' ')
        path = arg + used + 1;
    if (what == 'V' || what == 'C')
    {
        if ((*path != 'D' && *path != 'F') || path[1] != ' ')
            return;
        top = *path == 'D';
        path += 2;
    }
    snprintf(head, sizeof head, "%c %s\n", what, arg);
    r = row_find(id);
    if (r == NULL)
        send_text(c, head);
    else if (scan_fork(c, head) == 0)
    {
        if (what == 'D')
            look_diff(r->worktree);
        else if (what == 'L')
            look_dir(r->worktree, path);
        else if (what == 'C')
            look_color(r->worktree, top, path);
        else
            look_file(r->worktree, top, path);
        _exit(0);
    }
}

/*
 * Another agent for the same thread {{{1
 *
 * Claude takes the agent to use when it starts.  It is started again in the
 * same place, with the thread it had.
 */

/* The value of the text "key" in "json", a small object. */
    static int
json_text(const char *json, const char *key, char *out, size_t size)
{
    char want[64];
    const char *p;
    size_t n;

    snprintf(want, sizeof want, "\"%s\":", key);
    p = strstr(json, want);
    if (p == NULL)
        return 0;
    p += strlen(want);
    p += strspn(p, " \t\r\n");
    if (*p++ != '"')
        return 0;
    n = strcspn(p, "\"\\");
    if (p[n] != '"' || n >= size)
        return 0;
    memcpy(out, p, n);
    out[n] = '\0';
    return 1;
}

/* Only letters, digits and "extra": it becomes part of a shell command. */
    static int
is_plain(const char *s, const char *extra)
{
    if (*s == '\0' || *s == '-')
        return 0;
    for (; *s != '\0'; ++s)
        if (!isalnum((unsigned char)*s) && strchr(extra, *s) == NULL)
            return 0;
    return 1;
}

/*
 * The thread that the Claude with process group "pid" shows.  It keeps a file
 * for each running process.  Returns 0 when there is no thread to go on with.
 */
    static int
claude_thread(int pid, char *out, size_t size)
{
    char claude[PATH_MAX], dir[PATH_MAX + 32], path[PATH_MAX * 2];
    DIR *d;
    struct dirent *e;
    int found = 0;

    claude_dir(claude, sizeof claude);
    snprintf(dir, sizeof dir, "%s/sessions", claude);
    d = opendir(dir);
    while (d != NULL && !found && (e = readdir(d)) != NULL)
    {
        int p = atoi(e->d_name);
        size_t n = strlen(e->d_name);
        buf_T b;

        /* The helper makes the agent the leader of its own session. */
        if (p <= 1 || n < 6 || strcmp(e->d_name + n - 5, ".json") != 0
                                                || getsid(p) != (pid_t)pid)
            continue;
        memset(&b, 0, sizeof b);
        snprintf(path, sizeof path, "%s/%s", dir, e->d_name);
        found = read_file(path, &b, 65536) && buf_add(&b, "", 1)
            && json_text(b.s, "sessionId", out, size) && is_plain(out, "-_");
        buf_free(&b);
    }
    if (d != NULL)
        closedir(d);
    if (!found)
        return 0;

    /* It is not written before the first message. */
    found = 0;
    snprintf(dir, sizeof dir, "%s/projects", claude);
    d = opendir(dir);
    while (d != NULL && !found && (e = readdir(d)) != NULL)
    {
        if (e->d_name[0] == '.')
            continue;
        snprintf(path, sizeof path, "%s/%s/%s.jsonl", dir, e->d_name, out);
        found = access(path, R_OK) == 0;
    }
    if (d != NULL)
        closedir(d);
    return found;
}

/* "cmd" without the arguments that choose an agent or a thread. */
    static void
claude_command(const char *cmd, char *out, size_t size)
{
    size_t u = 0;
    int skip = 0;

    out[0] = '\0';
    /* Taking a quoted argument apart is for a shell. */
    if (strpbrk(cmd, "'\"\\$`;|&<>()") != NULL)
    {
        snprintf(out, size, "%s", cmd);
        return;
    }
    while (*cmd != '\0')
    {
        size_t n;

        cmd += strspn(cmd, " \t");
        n = strcspn(cmd, " \t");
        if (n == 0)
            break;
        if (skip && *cmd != '-')
        {
            skip = 0;
            cmd += n;
            continue;
        }
        skip = 0;
#define IS(s) (n == sizeof(s) - 1 && strncmp(cmd, s, n) == 0)
        if (IS("--agent") || IS("--resume") || IS("-r"))
            skip = 1;
        else if (!IS("--continue") && !IS("-c")
                && strncmp(cmd, "--agent=", 8) != 0
                && strncmp(cmd, "--resume=", 9) != 0
                && u + n + 2 < size)
        {
            if (u > 0)
                out[u++] = ' ';
            memcpy(out + u, cmd, n);
            u += n;
            out[u] = '\0';
        }
#undef IS
        cmd += n;
    }
}

/* Let the agent of session "id" go on as "name", "" is the usual one. */
    static void
load_agent(conn_T *c, int id, const char *name)
{
    agent_T *a = agent_find(id);
    row_T *r = row_find(id);
    char prog[64], base[1100], thread[128], with[160], text[3072];
    int n;

    if (a == NULL || r == NULL)
        return;
    cmd_name(a->cmd, prog, sizeof prog);
    if (strcmp(prog, "claude") != 0)
    {
        send_text(c, "E This agent cannot be changed from here.");
        return;
    }
    if (r->agent == 2)
    {
        send_text(c, "E The agent is working. Load another one when it is "
                                                                "done.");
        return;
    }
    if (*name != '\0' && !is_plain(name, "-_.:"))
    {
        send_text(c, "E That agent has a name that cannot be used here.");
        return;
    }
    claude_command(a->cmd, base, sizeof base);
    with[0] = '\0';
    if (claude_thread(a->pid, thread, sizeof thread))
        snprintf(with, sizeof with, " --resume %s", thread);
    n = snprintf(text, sizeof text, "%s%s%s%s", base,
                            *name != '\0' ? " --agent " : "", name, with) + 1;
    /* After the NUL: what to run when that does not start. */
    n += snprintf(text + n, sizeof text - (size_t)n, "%s%s", base, with);
    agent_send(a, "RESTART", text, (size_t)n);
}

/*
 * Messages from a browser {{{1
 */
    static void
conn_close(conn_T *c)
{
    if (c->state == CN_FREE)
        return;
    close(c->fd);
    buf_free(&c->in);
    buf_free(&c->out);
    buf_free(&c->part);
    memset(c, 0, sizeof *c);
    c->fd = -1;
    c->state = CN_FREE;
}

/* The devices changed, or what they show. */
    static void
tell_devices(void)
{
    conn_T *c, *last = NULL;
    int n = 0;

    FOR_CONNS(c)
        if (c->state == CN_OPEN)
        {
            ++n;
            if (last == NULL || c->heard > last->heard)
                last = c;
        }
    if (n != told_devices)
        tell("DEVICES %d", n);
    told_devices = n;
    n = last != NULL ? last->view : 0;
    if (n != told_view)
        tell("VIEW %d", n);
    told_view = n;
}

    static void
take_size(const conn_T *from, const char *s)
{
    int rows, cols;
    agent_T *a;
    conn_T *c;

    /* A device that shows no session leaves the one that does alone. */
    if (from->view == 0)
        FOR_CONNS(c)
            if (c->state == CN_OPEN && c->view != 0)
                return;

    if (sscanf(s, "%d %d", &rows, &cols) != 2 || rows < 5 || cols < 20
                                            || rows > 1000 || cols > 500
                                    || (rows == want_rows && cols == want_cols))
        return;
    want_rows = rows;
    want_cols = cols;
    FOR_AGENTS(a)
        if (a->fd >= 0 && a->id > 0)
            agent_size(a);
}

/* One message, decrypted.  It ends in a NUL that is not counted in "n". */
    static void
conn_message(conn_T *c, char *s, size_t n)
{
    char *arg = memchr(s, ' ', n);
    size_t word = arg != NULL ? (size_t)(arg - s) : n;
    size_t left;
    int id, used = 0;
    agent_T *a;

    arg = arg != NULL ? arg + 1 : s + n;
    left = n - (size_t)(arg - s);
#define IS(w) (word == sizeof(w) - 1 && memcmp(s, w, word) == 0)
    if (IS("KEY"))
    {
        a = agent_find(c->view);
        if (a != NULL && left > 0 && left <= 32768)
            agent_send(a, "KEY", arg, left);
    }
    else if (IS("PING"))
        send_text(c, "P");
    else if (IS("SIZE"))
        take_size(c, arg);
    else if (IS("OPEN"))
    {
        /* What it still has of this session, from when it last showed it. */
        unsigned epoch = 0, seq = 0;
        int from = 0;

        if (sscanf(arg, "%d %u %u %d", &id, &epoch, &seq, &from) < 1)
            return;
        c->view = id > 0 ? id : 0;
        c->epoch = epoch;
        c->seq = seq;
        c->from = c->more = from;
        a = agent_find(id);
        if (a != NULL && (epoch != a->epoch || seq > a->seq || from < 0))
            c->epoch = 0;
        tell_devices();
    }
    else if (IS("MORE"))
    {
        if (sscanf(arg, "%d %d", &id, &used) == 2 && id == c->view
                                            && used >= 0 && used < c->more)
            c->more = used;
    }
    else if (IS("SAY"))
    {
        if (sscanf(arg, "%d %n", &id, &used) < 1 || used <= 0
                                                    || (size_t)used >= left)
            return;
        a = agent_find(id);
        if (a != NULL)
            agent_send(a, "SAY", arg + used, left - (size_t)used);
        else
            send_text(c, "E No agent runs in this session.");
    }
    else if (IS("LIST"))
        scan_start(c, atoi(arg));
    else if (IS("DIFF"))
        look(c, 'D', arg, left);
    else if (IS("DIR"))
        look(c, 'L', arg, left);
    else if (IS("FILE"))
        look(c, 'V', arg, left);
    else if (IS("COLOR"))
        look(c, 'C', arg, left);
    else if (IS("LOAD"))
    {
        if (sscanf(arg, "%d %n", &id, &used) >= 1)
            load_agent(c, id, used > 0 ? arg + used : "");
    }
    else if (IS("CREATE") || IS("CLOSE") || IS("AGENT"))
    {
        /* These are for the parent, each is one line. */
        if (strlen(arg) == left && left < 600
                                        && strpbrk(arg, "\r\n") == NULL)
            tell("%.*s %s", (int)word, s, arg);
    }
#undef IS
}

/* A message in the WebSocket.  Returns 0 to close the connection. */
    static int
conn_frame(conn_T *c, unsigned char *s, size_t n)
{
    if (c->state == CN_NONCE)
    {
        static const unsigned char in_name[16] = "aVim client key";
        static const unsigned char out_name[16] = "aVim server key";
        unsigned char mine[16], k[32], head[2];

        if (n != 17 || s[0] != 1 || !random_bytes(mine, sizeof mine))
            return 0;
        chacha_derive(link_key, s + 1, k);
        chacha_derive(k, mine, k);
        chacha_derive(k, in_name, c->key_in);
        chacha_derive(k, out_name, c->key_out);
        head[0] = 0x82;
        head[1] = sizeof mine;
        c->state = CN_LOGIN;
        return buf_add(&c->out, head, 2) && buf_add(&c->out, mine, 16);
    }
    if (!unseal(c->key_in, c->count_in, s, n))
        return 0;
    ++c->count_in;
    n -= TAG_BYTES;
    s[n] = '\0';                    /* where the tag was */
    c->heard = now_ms();
    if (c->state == CN_LOGIN)
    {
        conn_T *o, *old = NULL;
        int devices = 0;

        c->state = CN_OPEN;
        c->need_table = 1;
        FOR_CONNS(o)
            if (o->state == CN_OPEN)
            {
                ++devices;
                if (o != c && (old == NULL || o->heard < old->heard))
                    old = o;
            }
        /* A phone that lost the network leaves its old connection behind. */
        if (devices > SV_DEVICES && old != NULL)
            conn_close(old);
        tell_devices();
    }
    conn_message(c, (char *)s, n);
    return 1;
}

/* Take the WebSocket frames from what was read. */
    static int
conn_frames(conn_T *c)
{
    while (c->state != CN_FREE)
    {
        unsigned char *p = (unsigned char *)c->in.s + c->in.off;
        size_t have = c->in.len - c->in.off;
        size_t head = 2, n, i;
        int op;
        size_t max = c->state == CN_OPEN ? SV_MESSAGE : 4096;

        if (have < 2)
            return 1;
        op = p[0] & 15;
        n = p[1] & 127;
        if ((p[1] & 128) == 0 || (p[0] & 0x70) != 0)
            return 0;               /* a browser always masks */
        if (n == 126)
        {
            head = 4;
            if (have < head)
                return 1;
            n = (size_t)p[2] << 8 | p[3];
        }
        else if (n == 127)
        {
            head = 10;
            if (have < head)
                return 1;
            if ((p[2] | p[3] | p[4] | p[5]) != 0)
                return 0;
            n = (size_t)p[6] << 24 | (size_t)p[7] << 16 | (size_t)p[8] << 8
                                                                    | p[9];
        }
        if (n > max || c->part.len + n > max)
            return 0;
        if (have < head + 4 + n)
            return 1;
        for (i = 0; i < n; ++i)
            p[head + 4 + i] ^= p[head + (i & 3)];
        p += head + 4;
        c->in.off += head + 4 + n;
        if (op == 8)
            return 0;
        if (op == 9)
        {
            unsigned char pong[2];

            pong[0] = 0x8a;
            pong[1] = (unsigned char)n;
            if (n > 125 || !buf_add(&c->out, pong, 2)
                                                || !buf_add(&c->out, p, n))
                return 0;
            continue;
        }
        if (op == 10)
            continue;
        if ((c->in.s[c->in.off - head - 4 - n] & 128) != 0
                                                    && c->part.len == 0)
        {
            if (!conn_frame(c, p, n))
                return 0;
            continue;
        }
        if (!buf_add(&c->part, p, n))
            return 0;
        if ((c->in.s[c->in.off - head - 4 - n] & 128) != 0)
        {
            int ok = conn_frame(c, (unsigned char *)c->part.s, c->part.len);

            c->part.off = c->part.len = 0;
            if (!ok)
                return 0;
        }
    }
    return 1;
}

/* The value of the header "name", "" when it is not there. */
    static void
header(const char *req, const char *name, char *out, size_t size)
{
    size_t n = strlen(name);
    const char *p = req;

    out[0] = '\0';
    while ((p = strstr(p, "\r\n")) != NULL)
    {
        p += 2;
        if (strncasecmp(p, name, n) == 0 && p[n] == ':')
        {
            p += n + 1;
            p += strspn(p, " \t");
            n = strcspn(p, "\r\n");
            if (n >= size)
                n = size - 1;
            memcpy(out, p, n);
            out[n] = '\0';
            return;
        }
    }
}

    static int
conn_request(conn_T *c)
{
    char *req, *end;
    char upgrade[64], key[64], host[128], origin[128];

    if (!buf_add(&c->in, "", 1))
        return 0;
    --c->in.len;
    req = c->in.s + c->in.off;
    end = strstr(req, "\r\n\r\n");
    if (end == NULL)
        return c->in.len - c->in.off < SV_HEAD;
    end[2] = '\0';
    c->in.off += (size_t)(end + 4 - req);
    header(req, "Upgrade", upgrade, sizeof upgrade);
    header(req, "Sec-WebSocket-Key", key, sizeof key);
    header(req, "Host", host, sizeof host);
    header(req, "Origin", origin, sizeof origin);
    /* The page of another site has no business here. */
    if (strncmp(origin, "http://", 7) != 0 || strcmp(origin + 7, host) != 0)
        key[0] = '\0';
    if (strncmp(req, "GET /ws ", 8) == 0 && strcasecmp(upgrade, "websocket")
                                                    == 0 && key[0] != '\0')
    {
        char text[128], accept[32];
        unsigned char sum[20];

        snprintf(text, sizeof text,
                        "%s258EAFA5-E914-47DA-95CA-C5AB0DC85B11", key);
        sha1((unsigned char *)text, strlen(text), sum);
        base64(sum, sizeof sum, accept, 0);
        c->state = CN_NONCE;
        return buf_fmt(&c->out, "HTTP/1.1 101 Switching Protocols\r\n"
                "Upgrade: websocket\r\nConnection: Upgrade\r\n"
                "Sec-WebSocket-Accept: %s\r\n\r\n", accept)
            && conn_frames(c);
    }
    c->state = CN_CLOSING;
    if (strncmp(req, "GET / ", 6) == 0)
        return buf_add(&c->out, page.s, page.len);
    return buf_fmt(&c->out, "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\n"
                                            "Connection: close\r\n\r\n");
}

/* Returns 0 when the connection is to be closed. */
    static int
conn_read(conn_T *c)
{
    for (;;)
    {
        ssize_t n;

        if (!buf_room(&c->in, 16384))
            return 0;
        n = recv(c->fd, c->in.s + c->in.len, 16384, 0);
        if (n < 0 && errno == EINTR)
            continue;
        if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK))
            return 1;
        if (n <= 0)
            return 0;
        c->in.len += (size_t)n;
        if (c->state == CN_HTTP)
        {
            if (!conn_request(c))
                return 0;
        }
        else if (c->state == CN_CLOSING)
            c->in.off = c->in.len;
        else if (!conn_frames(c))
            return 0;
        if (n < 16384)
            return 1;
    }
}

    static void
conn_accept(void)
{
    struct sockaddr_in peer;
    socklen_t len = sizeof peer;
    int fd;

    while ((fd = accept(net_fd, (struct sockaddr *)&peer, &len)) >= 0)
    {
        conn_T *c, *to = NULL;
        int on = 1;

        len = sizeof peer;
        if (peer.sin_family != AF_INET || !peer_is_local(&peer))
        {
            close(fd);
            continue;
        }
        /* A free place, or that of the oldest one that did not show the key:
         * those cannot keep a device out. */
        for (c = conns; c < conns + SV_CONN; ++c)
            if (c->state == CN_FREE)
            {
                to = c;
                break;
            }
            else if (c->state != CN_OPEN
                                    && (to == NULL || c->since < to->since))
                to = c;
        if (to == NULL)
        {
            close(fd);
            continue;
        }
        conn_close(to);
        fd_setup(fd);
        (void)setsockopt(fd, SOL_SOCKET, SO_KEEPALIVE, &on, sizeof on);
#ifdef TCP_KEEPIDLE
        on = 30;
        (void)setsockopt(fd, IPPROTO_TCP, TCP_KEEPIDLE, &on, sizeof on);
#endif
#ifdef TCP_KEEPINTVL
        on = 10;
        (void)setsockopt(fd, IPPROTO_TCP, TCP_KEEPINTVL, &on, sizeof on);
#endif
#ifdef TCP_KEEPCNT
        on = 3;
        (void)setsockopt(fd, IPPROTO_TCP, TCP_KEEPCNT, &on, sizeof on);
#endif
#ifdef TCP_NOTSENT_LOWAT
        /* Do not say that there is room while old frames still wait. */
        on = SV_LOWAT;
        (void)setsockopt(fd, IPPROTO_TCP, TCP_NOTSENT_LOWAT, &on, sizeof on);
#endif
        memset(to, 0, sizeof *to);
        to->fd = fd;
        to->state = CN_HTTP;
        to->since = to->heard = now_ms();
    }
}

/*
 * The parent {{{1
 */
    static void
rows_free(row_T *rows, int *n)
{
    while (*n > 0)
        free(rows[--*n].text);
}

/* "id name accent on worktree agent added deleted fresh", tab separated. */
    static void
take_row(const char *s)
{
    row_T *r = &coming[coming_n];
    const char *p = s;
    int i;

    if (coming_n >= SV_SESS)
        return;
    memset(r, 0, sizeof *r);
    r->id = atoi(s);
    for (i = 1; i < 6 && p != NULL; ++i)
    {
        p = strchr(p, '\t');
        if (p != NULL)
            ++p;
        if (i == 4 && p != NULL)
            snprintf(r->worktree, sizeof r->worktree, "%.*s",
                                                (int)strcspn(p, "\t"), p);
        if (i == 5 && p != NULL)
            r->agent = atoi(p);
    }
    r->text = malloc(strlen(s) + 1);
    if (r->text == NULL || r->id <= 0)
    {
        free(r->text);
        return;
    }
    strcpy(r->text, s);
    ++coming_n;
}

    static void
parent_line(char *s)
{
    char text[700];

    if (strcmp(s, "TABLE") == 0)
    {
        in_table = 1;
        rows_free(coming, &coming_n);
    }
    else if (in_table && strcmp(s, "END") == 0)
    {
        in_table = 0;
        rows_free(table, &table_n);
        memcpy(table, coming, sizeof table);
        table_n = coming_n;
        coming_n = 0;
        tables_changed();
    }
    else if (in_table)
        take_row(s);
    else if (strncmp(s, "ERR ", 4) == 0)
    {
        /* The name of the program is not needed on its own page. */
        s += 4;
        if (strncmp(s, "aVim: ", 6) == 0)
            s += 6;
        snprintf(text, sizeof text, "E %s", s);
        send_all(text);
    }
    else if (strncmp(s, "CREATED ", 8) == 0)
    {
        snprintf(text, sizeof text, "N %d", atoi(s + 8));
        send_all(text);
    }
    else if (strcmp(s, "STOP") == 0)
        stopping = 1;
}

/* Returns 0 when the parent is gone. */
    static int
parent_read(void)
{
    for (;;)
    {
        ssize_t n;
        char *nl;

        if (!buf_room(&parent_in, 16384))
            return 0;
        n = recv(parent_fd, parent_in.s + parent_in.len, 16384, 0);
        if (n < 0 && errno == EINTR)
            continue;
        if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK))
            return 1;
        if (n <= 0)
            return 0;
        parent_in.len += (size_t)n;
        while ((nl = memchr(parent_in.s + parent_in.off, '\n',
                                    parent_in.len - parent_in.off)) != NULL)
        {
            char *s = parent_in.s + parent_in.off;

            *nl = '\0';
            parent_in.off = (size_t)(nl + 1 - parent_in.s);
            parent_line(s);
        }
    }
}

/*
 * Starting {{{1
 *
 * One step on each turn of the main loop, so that each is shown.
 */
enum {
    STEP_PAGE = 0,
    STEP_PORT,
    STEP_KEY,
    STEP_AGENTS,
    STEP_CHECK,
    STEP_UP
};

static int step = STEP_PAGE;
static long long step_since;
static int last_joined = -1;

/* Keep the computer awake as long as this process runs, when it can be. */
    static void
stay_awake(void)
{
    int p[2] = {-1, -1};
    pid_t pid;
    char me[24];

#ifndef __APPLE__
    /* "cat" ends when this process does and the pipe closes. */
    if (pipe(p) != 0)
        return;
    (void)fcntl(p[1], F_SETFD, FD_CLOEXEC);
#endif
    snprintf(me, sizeof me, "%ld", (long)getpid());
    pid = fork();
    if (pid == 0)
    {
        int null = open("/dev/null", O_RDWR);

        signal(SIGCHLD, SIG_DFL);
        signal(SIGPIPE, SIG_DFL);
        (void)dup2(p[0] >= 0 ? p[0] : null, 0);
        (void)dup2(null, 1);
        (void)dup2(null, 2);
        for (null = 3; null < 1024; ++null)
            close(null);
#ifdef __APPLE__
        execlp("caffeinate", "caffeinate", "-i", "-w", me, (char *)NULL);
#else
        execlp("systemd-inhibit", "systemd-inhibit", "--what=idle:sleep",
                "--who=aVim", "--why=Sessions are used from another device",
                "--mode=block", "cat", (char *)NULL);
#endif
        _exit(127);
    }
    if (p[0] >= 0)
        close(p[0]);
    if (pid < 0 && p[1] >= 0)
        close(p[1]);
}

/* Tell the parent the link, and the code of it. */
    static void
tell_link(void)
{
    unsigned char dark[QR_MAX * QR_MAX];
    char url[128], hex[QR_MAX * QR_MAX / 4 + 2];
    int n, i, k;

    snprintf(url, sizeof url, "http://%s:%d/#%s", inet_ntoa(lan), net_port,
                                                                link_text);
    tell("URL %s", url);
    n = avim_qr_make(url, dark);
    for (i = 0; i * 4 < n * n; ++i)
    {
        int v = 0;

        for (k = 0; k < 4; ++k)
            v = v << 1 | (i * 4 + k < n * n ? dark[i * 4 + k] : 0);
        hex[i] = "0123456789abcdef"[v];
    }
    hex[i] = '\0';
    tell("QR %d %s", n, hex);
}

    static void
start_port(void)
{
    const char *want = getenv("AVIM_SERVER_PORT");
    int port = want != NULL ? atoi(want) : 0;
    int fixed = port > 0 && port < 65536;
    int i;

    if (!lan_address(&lan))
    {
        fail("This computer is not in a local network.");
        return;
    }
    if (!fixed)
        port = SV_PORT;
    /* Another aVim may have the usual one. */
    for (i = 0; i < (fixed ? 1 : 20) && net_fd < 0; ++i)
        net_fd = open_port(INADDR_ANY, port + i);
    if (net_fd < 0 && !fixed)
        net_fd = open_port(INADDR_ANY, 0);
    if (net_fd < 0)
    {
        char text[80];

        snprintf(text, sizeof text, "Port %d cannot be used.", port);
        fail(text);
        return;
    }
    net_port = port_of(net_fd);
    step = STEP_KEY;
    tell("PROGRESS 45 Making the key of the link");
}

    static void
start_key(void)
{
    unsigned char raw[16];
    int i;

    relay_fd = open_port(INADDR_LOOPBACK, 0);
    if (relay_fd < 0 || !random_bytes(link_key, KEY_BYTES)
                                        || !random_bytes(raw, sizeof raw))
    {
        fail("The key of the link could not be made.");
        return;
    }
    /* A 128 bit key fills the 256 bits of the cipher twice. */
    memcpy(link_key + KEY_BYTES, link_key, KEY_BYTES);
    base64(link_key, KEY_BYTES, link_text, 1);
    for (i = 0; i < 16; ++i)
        sprintf(relay_token + i * 2, "%02x", raw[i]);
    /* The parent passes this on to the helpers. */
    tell("RELAY %d %s", port_of(relay_fd), relay_token);
    step = STEP_AGENTS;
    tell("PROGRESS 60 Connecting the agents");
}

    static void
start_agents(void)
{
    agent_T *a;
    int i, all = 0, joined = 0;

    for (i = 0; i < table_n; ++i)
        if (table[i].agent > 0)
            ++all;
    FOR_AGENTS(a)
        if (a->fd >= 0 && a->id > 0)
            ++joined;
    if (joined > all)
        joined = all;
    /* One that does not answer does not keep the others waiting. */
    if ((joined < all || table_n == 0) && now_ms() - step_since < 3000)
    {
        if (joined != last_joined && all > 0)
            tell("PROGRESS %d Connecting the agents, %d of %d",
                                    60 + 25 * joined / all, joined, all);
        last_joined = joined;
        return;
    }
    step = STEP_CHECK;
    tell("PROGRESS 90 Checking http://%s:%d", inet_ntoa(lan), net_port);
}

/* Connect to the address in the link, as a phone will. */
    static void
start_check(void)
{
    struct pollfd p;
    int err = 0;
    socklen_t len = sizeof err;

    if (check_fd < 0)
    {
        struct sockaddr_in to;

        check_fd = socket(AF_INET, SOCK_STREAM, 0);
        if (check_fd < 0)
        {
            fail("The server cannot be reached.");
            return;
        }
        fd_setup(check_fd);
        memset(&to, 0, sizeof to);
        to.sin_family = AF_INET;
        to.sin_addr = lan;
        to.sin_port = htons((unsigned short)net_port);
        (void)connect(check_fd, (struct sockaddr *)&to, sizeof to);
    }
    p.fd = check_fd;
    p.events = POLLOUT;
    p.revents = 0;
    if (poll(&p, 1, 0) <= 0)
    {
        if (now_ms() - step_since > 3000)
            fail("The server cannot be reached, a firewall may block it.");
        return;
    }
    (void)getsockopt(check_fd, SOL_SOCKET, SO_ERROR, &err, &len);
    close(check_fd);
    check_fd = -1;
    if (err != 0)
    {
        fail("The server cannot be reached, a firewall may block it.");
        return;
    }
    stay_awake();
    tell_link();
    tell("UP");
    step = STEP_UP;
}

    static void
start_step(void)
{
    int was = step;
    const char *dir = getenv("AVIM_SERVER_DIR");

    switch (step)
    {
        case STEP_PAGE:
            if (dir == NULL || !load_page(dir))
            {
                fail("The files of the web page cannot be read.");
                return;
            }
            step = STEP_PORT;
            tell("PROGRESS 25 Opening a port in the local network");
            break;
        case STEP_PORT:
            start_port();
            break;
        case STEP_KEY:
            start_key();
            break;
        case STEP_AGENTS:
            start_agents();
            break;
        case STEP_CHECK:
            start_check();
            break;
    }
    if (step != was)
        step_since = now_ms();
}

/* The computer can get another address, after it changed networks. */
    static void
check_address(void)
{
    static long long last = 0;
    struct in_addr now;

    if (now_ms() - last < 5000)
        return;
    last = now_ms();
    if (lan_address(&now) && now.s_addr != lan.s_addr)
    {
        lan = now;
        tell_link();
    }
}

/*
 * The main loop {{{1
 */
    static void
serve(void)
{
    static struct pollfd fds[4 + SV_CONN + SV_SESS + SV_SCANS];
    conn_T *c;
    agent_T *a;
    int i;

    for (i = 0; i < SV_SCANS; ++i)
        scans[i].fd = -1;
    while (!stopping)
    {
        int n = 0, at_conn, at_agent, at_scan;
        long long now = now_ms();

        if (step != STEP_UP)
            start_step();
        else
            check_address();
#define WATCH(f, e) (fds[n].fd = (f), fds[n].events = (e), \
                                                    fds[n++].revents = 0)
        WATCH(parent_fd, (short)(POLLIN
                                | (buf_empty(&parent_out) ? 0 : POLLOUT)));
        WATCH(net_fd, POLLIN);
        WATCH(relay_fd, POLLIN);
        at_conn = n;
        for (c = conns; c < conns + SV_CONN; ++c)
        {
            short e = POLLIN;

            if (c->state != CN_FREE && c->state != CN_OPEN
                                            && now - c->since > SV_LOGIN)
                conn_close(c);
            if (!buf_empty(&c->out) || (c->state == CN_OPEN && (c->need_table
                                || view_is_old(c, agent_find(c->view)))))
                e |= POLLOUT;
            WATCH(c->state == CN_FREE ? -1 : c->fd, e);
        }
        at_agent = n;
        FOR_AGENTS(a)
            WATCH(a->fd, (short)(POLLIN
                                    | (buf_empty(&a->out) ? 0 : POLLOUT)));
        at_scan = n;
        for (i = 0; i < SV_SCANS; ++i)
            WATCH(scans[i].fd, POLLIN);
#undef WATCH
        if (poll(fds, (nfds_t)n, step != STEP_UP ? 10 : 5000) < 0)
        {
            if (errno == EINTR)
                continue;
            return;
        }

        if ((fds[0].revents & (POLLIN | POLLHUP | POLLERR)) != 0
                                                        && !parent_read())
            stopping = 1;
        /* The agents first: what they changed goes out in this turn. */
        for (i = 0; i < SV_SESS; ++i)
            if (fds[at_agent + i].revents != 0 && agents[i].fd >= 0
                    && !agent_read(&agents[i]))
                agent_close(&agents[i]);
        for (i = 0; i < SV_SCANS; ++i)
            if (fds[at_scan + i].revents != 0 && scans[i].fd >= 0)
                scan_read(&scans[i]);
        for (i = 0; i < SV_CONN; ++i)
        {
            short e = fds[at_conn + i].revents;

            c = &conns[i];
            if (e == 0 || c->state == CN_FREE)
                continue;
            if ((e & (POLLIN | POLLHUP | POLLERR)) != 0 && !conn_read(c))
            {
                conn_close(c);
                continue;
            }
            if ((e & POLLOUT) == 0 && c->state == CN_OPEN)
                continue;
            if (!buf_flush(&c->out, c->fd))
            {
                conn_close(c);
                continue;
            }
            if (c->state == CN_OPEN && buf_empty(&c->out))
            {
                a = agent_find(c->view);
                if (c->need_table)
                    send_table(c);
                if (c->state == CN_OPEN && view_is_old(c, a))
                    send_view(c, a);
                if (!buf_flush(&c->out, c->fd))
                    conn_close(c);
            }
            else if (c->state == CN_CLOSING && buf_empty(&c->out))
            {
                /* Closing with something unread would throw the answer away
                 * on the way. */
                (void)shutdown(c->fd, SHUT_WR);
                c->since = now - SV_LOGIN + 1000;
            }
        }
        /* What browsers said goes to the agents at once. */
        for (i = 0; i < SV_SESS; ++i)
            if (agents[i].fd >= 0 && !buf_flush(&agents[i].out, agents[i].fd))
                agent_close(&agents[i]);
        if (fds[1].revents != 0)
            conn_accept();
        if (fds[2].revents != 0)
            agent_accept();
        tell_devices();
        if (!buf_flush(&parent_out, parent_fd))
            return;
    }

    /* Let the last words go out. */
    send_all("X");
    for (i = 0; i < 50; ++i)
    {
        struct timespec ts;
        int left = !buf_empty(&parent_out);

        (void)buf_flush(&parent_out, parent_fd);
        FOR_CONNS(c)
            if (c->state == CN_OPEN)
            {
                if (!buf_flush(&c->out, c->fd))
                    conn_close(c);
                else if (!buf_empty(&c->out))
                    left = 1;
            }
        if (!left)
            break;
        ts.tv_sec = 0;
        ts.tv_nsec = 10000000;
        nanosleep(&ts, NULL);
    }
}

    int
avimserver_wanted(int argc, char **argv)
{
    int i;

    for (i = 1; i < argc; ++i)
        if (strcmp(argv[i], "--avim-server") == 0)
            return 1;
    return 0;
}

/*
 * Run the server, this does not return.  The parent is on stdin: a socket in
 * both directions.
 */
    void
avimserver_run(const char *exe)
{
    agent_T *a;
    conn_T *c;

    signal(SIGPIPE, SIG_IGN);
    signal(SIGCHLD, SIG_IGN);
    FOR_AGENTS(a)
        a->fd = -1;
    for (c = conns; c < conns + SV_CONN; ++c)
        c->fd = -1;
    program = exe;
    parent_fd = dup(0);
    if (parent_fd < 0)
        exit(1);
    (void)dup2(open("/dev/null", O_RDWR), 0);
    fd_setup(parent_fd);
    step_since = now_ms();
    serve();
    exit(0);
}

#else /* _WIN32 */

    int
avimserver_wanted(int argc, char **argv)
{
    (void)argc;
    (void)argv;
    return 0;
}

    void
avimserver_run(const char *exe)
{
    (void)exe;
    exit(1);
}

#endif
