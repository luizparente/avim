/* vi:set ts=8 sts=4 sw=4 et:
 *
 * aVim: what its two web servers share, avimserver.c and avimpreview.c.
 * Everything is static, each of them has its own copy.
 */

#ifndef AVIMNET_H
#define AVIMNET_H

#include <errno.h>
#include <fcntl.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/socket.h>
#include <sys/types.h>
#include <time.h>
#include <unistd.h>

#ifndef MSG_NOSIGNAL
# define MSG_NOSIGNAL 0
#endif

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
 * Ports, files and requests {{{1
 */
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

#endif
