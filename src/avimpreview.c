/* vi:set ts=8 sts=4 sw=4 et:
 *
 * aVim preview server.
 *
 * ":preview" makes the editor start this process, as a job.  It serves a page
 * that shows a Markdown or Mermaid file, to a browser on this computer.  The
 * page does the work: it gets the text of the file and renders it, see
 * runtime/autoload/avim/preview.
 *
 *     editor <--- stdin, stdout ---> this process <--- loopback ---> browser
 *
 * The editor says, one line each:
 *     ROOT dir     the directory of the project, for the next SHOW
 *     SHOW path    the file to show, below that directory
 * and gets back:
 *     URL url      the address of the preview
 *     SHOWN n      the answer to SHOW, zero when no browser has the page open
 *     FAIL why     it cannot run
 *
 * The addresses are /token/what/root/path.  Since the path of the file is in
 * there, a browser finds the relative links and images of a document itself.
 *     v  the page          d  the text of a document
 *     f  an image          e  the events: the file changed, show another one
 *
 * A page keeps its events open.  When that was the last one, and it does not
 * come back soon, this process ends.  It also ends with the editor.
 *
 * Only this computer can connect.  Other web sites that are open in the
 * browser can try that too: they do not know the token.
 */

#ifndef _WIN32
# define _GNU_SOURCE
# ifdef __APPLE__
#  define _DARWIN_C_SOURCE
# endif
#endif

#include "avimpreview.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#ifndef _WIN32

#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <poll.h>
#include <signal.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <unistd.h>

#include "avimnet.h"

#define PV_CONN     48              /* connections */
#define PV_ROOTS    32              /* directories of projects */
#define PV_HEAD     16384           /* longest request */
#define PV_BODY     (1024 * 1024)   /* most code to color at a time */
#define PV_DOC      (16 * 1024 * 1024)  /* longest document */
#define PV_FILE     (64 * 1024 * 1024)  /* largest image */
#define PV_REQUEST  10000           /* ms to send a request */
#define PV_LOOK     200             /* ms between looks at the files */
#define PV_SETTLE   60              /* ms that a changed file must rest */
#define PV_GONE     1000            /* ms until a missing file is gone */
#define PV_OPENING  5000            /* ms for a browser to open the page */
#define PV_LEFT     30000           /* ms without a page, after there was one */
#define PV_NEVER    300000          /* ms to open the page for the first time */

enum {
    PC_FREE = 0,
    PC_HTTP,                        /* a request comes */
    PC_COLOR,                       /* waits for the colors of its code */
    PC_EVENTS,                      /* a page that is open */
    PC_CLOSING                      /* close when everything is sent */
};

typedef struct
{
    int         fd;
    int         state;
    long long   since;
    buf_T       in;
    buf_T       out;
    int         root;               /* the document that a page shows */
    char        *rel;
    char        sig[96];            /* what the page knows about the file */
    char        seen[96];           /* what was seen last */
    long long   seen_at;
    int         color_fd;           /* output of the child */
    buf_T       color;
} pconn_T;

static pconn_T  pconns[PV_CONN];
static char     *roots[PV_ROOTS];   /* real paths */
static int      roots_n;
static int      cur_root = -1;      /* what the editor wants to show */
static char     *cur_rel;
static int      net_fd = -1;
static buf_T    editor_in;
static buf_T    page;               /* without the header */
static char     token[32];
static char     nonce[32];
static const char *page_dir;
static const char *program;
static long long opening;           /* a page is being opened until then */
static long long left_at;           /* since when there is no page */
static int      was_open;           /* there was one since the last SHOW */
static int      stopping;

#define FOR_PCONNS(c) for ((c) = pconns; (c) < pconns + PV_CONN; ++(c)) \
                                                if ((c)->state != PC_FREE)

/* Say something to the editor, one line. */
    static void
tell(const char *word, const char *arg)
{
    printf("%s%s%s\n", word, *arg == '\0' ? "" : " ", arg);
    fflush(stdout);
}

/*
 * Files {{{1
 */
    static const char *
extension(const char *path)
{
    const char *name = strrchr(path, '/');
    const char *dot = strrchr(name != NULL ? name : path, '.');

    return dot != NULL ? dot + 1 : "";
}

/* The same files as SUPPORTED in autoload/avim/preview.vim. */
    static int
is_document(const char *path)
{
    static const char *const names[] = {"md", "markdown", "mermaid", "mmd",
                                                                        NULL};
    int i;

    for (i = 0; names[i] != NULL; ++i)
        if (strcasecmp(extension(path), names[i]) == 0)
            return 1;
    return 0;
}

/* NULL when it is not an image.  Nothing else is served. */
    static const char *
image_type(const char *path)
{
    static const char *const types[][2] = {
        {"png", "image/png"}, {"jpg", "image/jpeg"}, {"jpeg", "image/jpeg"},
        {"gif", "image/gif"}, {"svg", "image/svg+xml"},
        {"webp", "image/webp"}, {"avif", "image/avif"}, {"bmp", "image/bmp"},
        {"apng", "image/apng"}, {"ico", "image/x-icon"}, {NULL, NULL}
    };
    int i;

    for (i = 0; types[i][0] != NULL; ++i)
        if (strcasecmp(extension(path), types[i][0]) == 0)
            return types[i][1];
    return NULL;
}

/*
 * The file "rel" in "root", with all links followed.  Returns 0 when it is not
 * there, is not a file, or is not below the directory.
 */
    static int
real_file(int root, const char *rel, char *out, struct stat *st)
{
    char path[PATH_MAX];
    size_t n = strlen(roots[root]);

    if ((size_t)snprintf(path, sizeof path, "%s/%s", roots[root], rel)
                                                            >= sizeof path
            || realpath(path, out) == NULL)
        return 0;
    /* The root can be "/", which ends in a slash already. */
    if (n == 1)
        n = 0;
    return strncmp(out, roots[root], n) == 0 && out[n] == '/'
                            && stat(out, st) == 0 && S_ISREG(st->st_mode);
}

/* Something that is different when the file changed, "" when it is gone. */
    static void
signature(int root, const char *rel, char *out, size_t size)
{
    char path[PATH_MAX];
    struct stat st;

    *out = '\0';
    if (!is_document(rel) || !real_file(root, rel, path, &st))
        return;
#ifdef __APPLE__
# define NSEC st_mtimespec.tv_nsec
#else
# define NSEC st_mtim.tv_nsec
#endif
    snprintf(out, size, "%lld.%ld.%lld.%llu", (long long)st.st_mtime,
                            (long)st.NSEC, (long long)st.st_size,
                            (unsigned long long)st.st_ino);
}

/* Put "s" in "b", for the path of an address. */
    static int
add_quoted(buf_T *b, const char *s)
{
    for (; *s != '\0'; ++s)
    {
        unsigned char c = (unsigned char)*s;
        int ok = (c >= '0' && c <= '9') || (c >= 'A' && c <= 'Z')
                || (c >= 'a' && c <= 'z') || strchr("/-_.~", c) != NULL;

        if (!(ok ? buf_add(b, s, 1) : buf_fmt(b, "%%%02X", c)))
            return 0;
    }
    return 1;
}

/* Take the quotes from a path, in place.  Returns 0 when it is not one that
 * stays below its directory. */
    static int
unquote(char *s)
{
    char *from = s, *to = s;
    char *p;

    while (*from != '\0')
    {
        unsigned v = (unsigned char)*from++;

        if (v == '%')
        {
            if (sscanf(from, "%2x", &v) != 1
                                    || strspn(from, "0123456789abcdefABCDEF") < 2)
                return 0;
            from += 2;
        }
        if (v < ' ')
            return 0;
        *to++ = (char)v;
    }
    *to = '\0';
    for (p = s; ; ++p)
    {
        size_t n = strcspn(p, "/");

        if (n == 0 || (n == 1 && *p == '.') || (n == 2 && p[0] == '.'
                    && p[1] == '.') || (n == 4 && strncmp(p, ".git", 4) == 0))
            return 0;
        p += n;
        if (*p == '\0')
            return 1;
    }
}

/*
 * The page {{{1
 *
 * Its style and its scripts are put in it, where the names of the files are
 * between "{{" and "}}".  "{{nonce}}" is for the scripts that may run.
 */
    static int
load_page(void)
{
    char path[PATH_MAX];
    unsigned char raw[16];
    buf_T html;
    char *p, *end;
    int ok;

    memset(&html, 0, sizeof html);
    snprintf(path, sizeof path, "%s/index.html", page_dir);
    ok = random_bytes(raw, sizeof raw) && read_file(path, &html, 1024 * 1024);
    base64(raw, sizeof raw, nonce, 1);
    p = html.s;
    end = p + html.len;
    while (ok && p < end)
    {
        char *mark = memmem(p, (size_t)(end - p), "{{", 2);
        char *stop = mark == NULL ? NULL
                                : memmem(mark, (size_t)(end - mark), "}}", 2);

        if (stop == NULL)
        {
            ok = buf_add(&page, p, (size_t)(end - p));
            break;
        }
        ok = buf_add(&page, p, (size_t)(mark - p));
        *stop = '\0';
        mark += 2;
        if (strcmp(mark, "nonce") == 0)
            ok = ok && buf_add(&page, nonce, strlen(nonce));
        else
        {
            snprintf(path, sizeof path, "%s/%s", page_dir, mark);
            ok = ok && read_file(path, &page, page.len + 4 * 1024 * 1024);
        }
        p = stop + 2;
    }
    buf_free(&html);
    return ok;
}

/*
 * Connections {{{1
 */
    static void
conn_close(pconn_T *c)
{
    if (c->state == PC_FREE)
        return;
    if (c->state == PC_EVENTS)
        left_at = now_ms();
    if (c->color_fd >= 0)
        close(c->color_fd);
    close(c->fd);
    free(c->rel);
    buf_free(&c->in);
    buf_free(&c->out);
    buf_free(&c->color);
    memset(c, 0, sizeof *c);
    c->fd = c->color_fd = -1;
}

    static int
pages_open(void)
{
    pconn_T *c;
    int n = 0;

    FOR_PCONNS(c)
        if (c->state == PC_EVENTS)
            ++n;
    return n;
}

/* The start of an answer, "more" are other header lines. */
    static int
answer(pconn_T *c, const char *status, const char *type, size_t len,
        const char *more)
{
    c->state = PC_CLOSING;
    return buf_fmt(&c->out, "HTTP/1.1 %s\r\nContent-Type: %s\r\n"
                "Content-Length: %lu\r\n", status, type, (unsigned long)len)
        && buf_fmt(&c->out, "Connection: close\r\nCache-Control: no-store\r\n"
                "Referrer-Policy: no-referrer\r\n"
                "Cross-Origin-Resource-Policy: same-origin\r\n"
                "X-Content-Type-Options: nosniff\r\n")
        && buf_add(&c->out, more, strlen(more))
        && buf_add(&c->out, "\r\n", 2);
}

    static int
answer_error(pconn_T *c, const char *status)
{
    return answer(c, status, "text/plain", 0, "");
}

    static int
answer_page(pconn_T *c, int remote)
{
    char more[480];

    /* What a document asks for is never loaded from the network, unless the
     * reader wants to see these images. */
    snprintf(more, sizeof more, "Content-Security-Policy: default-src 'none'; "
            "script-src 'nonce-%s'; style-src 'unsafe-inline'; "
            "img-src 'self' data:%s; connect-src 'self'; base-uri 'none'; "
            "form-action 'none'; frame-ancestors 'none'\r\n",
            nonce, remote ? " https: http:" : "");
    opening = now_ms() + PV_OPENING;
    return answer(c, "200 OK", "text/html; charset=utf-8", page.len, more)
                                    && buf_add(&c->out, page.s, page.len);
}

/* Answer with the file "path", that is not larger than "max". */
    static int
answer_file(pconn_T *c, const char *path, const char *type, size_t max,
        const char *more)
{
    buf_T b;
    int ok;

    memset(&b, 0, sizeof b);
    /* One byte more tells that it is too large. */
    if (!read_file(path, &b, max + 1) && b.len <= max)
        ok = answer_error(c, "404 Not Found");
    else if (b.len > max)
        ok = answer_error(c, "413 Content Too Large");
    else
        ok = answer(c, "200 OK", type, b.len, more)
                                            && buf_add(&c->out, b.s, b.len);
    buf_free(&b);
    return ok;
}

    static int
send_event(pconn_T *c, const char *word, const char *arg)
{
    return buf_fmt(&c->out, "data: %s ", word)
                && buf_add(&c->out, arg, strlen(arg))
                && buf_add(&c->out, "\n\n", 2);
}

/* A page that shows "rel" is open.  It hears at once what the file is like, so
 * a change between loading it and this is not missed. */
    static int
start_events(pconn_T *c, int root, const char *rel)
{
    c->rel = strdup(rel);
    if (c->rel == NULL)
        return 0;
    c->root = root;
    c->state = PC_EVENTS;
    c->seen_at = now_ms();
    was_open = 1;
    opening = 0;
    signature(root, rel, c->sig, sizeof c->sig);
    strcpy(c->seen, c->sig);
    return buf_fmt(&c->out, "HTTP/1.1 200 OK\r\n"
                "Content-Type: text/event-stream\r\nConnection: close\r\n"
                "Cache-Control: no-store\r\n"
                "X-Content-Type-Options: nosniff\r\n\r\nretry: 1000\n\n")
        && send_event(c, c->sig[0] == '\0' ? "gone" : "file", c->sig);
}

/*
 * Look at the files of the pages.  One that changed is only reported when it
 * was the same twice: it may still be written.  An editor can also remove a
 * file and put a new one in its place.  Returns when to look again, in ms.
 */
    static int
look_at_files(void)
{
    static long long last = 0;
    long long now = now_ms();
    int next = PV_LOOK;
    pconn_T *c;

    if (now - last < PV_SETTLE)
        return PV_SETTLE;
    last = now;
    FOR_PCONNS(c)
    {
        char sig[sizeof c->sig];

        if (c->state != PC_EVENTS)
            continue;
        signature(c->root, c->rel, sig, sizeof sig);
        if (strcmp(sig, c->seen) != 0)
        {
            strcpy(c->seen, sig);
            c->seen_at = now;
        }
        if (strcmp(sig, c->sig) == 0)
            continue;
        next = PV_SETTLE;
        if (now - c->seen_at >= (sig[0] == '\0' ? PV_GONE : PV_SETTLE))
        {
            strcpy(c->sig, sig);
            if (!send_event(c, sig[0] == '\0' ? "gone" : "file", sig))
                conn_close(c);
        }
    }
    return next;
}

/*
 * The colors of the code in a document {{{1
 *
 * aVim has the rules for them, see preview/paint.vim.  It runs without a
 * terminal and without the settings of the user, and gets not much time.
 */
    static int
start_color(pconn_T *c, const char *code, size_t len)
{
    const char *tmp = getenv("TMPDIR");
    const char *cut = strstr(page_dir, "/autoload/avim/preview");
    char name[PATH_MAX], script[PATH_MAX], runtime[PATH_MAX];
    int p[2], fd;
    size_t done = 0;
    pid_t pid;

    if (cut == NULL)
        return answer_error(c, "500 Internal Server Error");
    snprintf(runtime, sizeof runtime, "%.*s", (int)(cut - page_dir), page_dir);
    snprintf(script, sizeof script, "%s/paint.vim", page_dir);
    snprintf(name, sizeof name, "%s/avimpreviewXXXXXX",
                                tmp != NULL && *tmp != '\0' ? tmp : "/tmp");
    fd = mkstemp(name);
    if (fd < 0)
        return answer_error(c, "500 Internal Server Error");
    /* Only the child reads it, and it is gone when that ends. */
    (void)unlink(name);
    while (done < len)
    {
        ssize_t n = write(fd, code + done, len - done);

        if (n < 0 && errno == EINTR)
            continue;
        if (n <= 0)
            break;
        done += (size_t)n;
    }
    if (done < len || lseek(fd, 0, SEEK_SET) != 0 || pipe(p) != 0)
    {
        close(fd);
        return answer_error(c, "500 Internal Server Error");
    }
    pid = fork();
    if (pid == 0)
    {
        const char *argv[] = {program, "-u", "NONE", "-i", "NONE", "-n", "-N",
                                                "-es", "-S", script, NULL};
        int null = open("/dev/null", O_RDWR);
        int from = fcntl(fd, F_DUPFD, 10);
        int to = fcntl(p[1], F_DUPFD, 10);
        int i;

        (void)dup2(null, 0);
        (void)dup2(to, 1);
        (void)dup2(null, 2);
        (void)dup2(from, 3);
        for (i = 4; i < 256; ++i)
            close(i);
        signal(SIGPIPE, SIG_DFL);
        signal(SIGCHLD, SIG_DFL);
        (void)setenv("VIMRUNTIME", runtime, 1);
        (void)setenv("AVIM_PAINT_FILE", "/dev/fd/3", 1);
        alarm(12);
        execv(program, (char *const *)argv);
        _exit(127);
    }
    close(fd);
    close(p[1]);
    if (pid < 0)
    {
        close(p[0]);
        return answer_error(c, "500 Internal Server Error");
    }
    (void)fcntl(p[0], F_SETFD, FD_CLOEXEC);
    (void)fcntl(p[0], F_SETFL, O_NONBLOCK);
    c->color_fd = p[0];
    c->state = PC_COLOR;
    return 1;
}

/* Returns 0 when the connection is to be closed. */
    static int
read_color(pconn_T *c)
{
    for (;;)
    {
        ssize_t n;

        if (!buf_room(&c->color, 16384))
            return 0;
        n = read(c->color_fd, c->color.s + c->color.len, 16384);
        if (n < 0 && errno == EINTR)
            continue;
        if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK))
            return 1;
        if (n > 0)
        {
            c->color.len += (size_t)n;
            continue;
        }
        close(c->color_fd);
        c->color_fd = -1;
        return answer(c, "200 OK", "text/plain; charset=utf-8", c->color.len,
                    "") && buf_add(&c->out, c->color.s, c->color.len);
    }
}

/*
 * Requests {{{1
 */

/* Whether "host" is this computer.  The port can be another one, when the
 * preview is used through a tunnel. */
    static int
host_ok(const char *host)
{
    static const char *const names[] = {"127.0.0.1", "localhost", NULL};
    int i;

    for (i = 0; names[i] != NULL; ++i)
    {
        size_t n = strlen(names[i]);

        if (strncasecmp(host, names[i], n) == 0
                                        && (host[n] == '\0' || host[n] == ':'))
            return 1;
    }
    return 0;
}

/* "/token/" alone: go to the file that the editor shows. */
    static int
answer_start(pconn_T *c)
{
    buf_T b;
    int ok;

    if (cur_rel == NULL)
        return answer_error(c, "404 Not Found");
    memset(&b, 0, sizeof b);
    ok = buf_fmt(&b, "HTTP/1.1 302 Found\r\nLocation: /%s/v/%d/", token,
                                                                    cur_root)
        && add_quoted(&b, cur_rel)
        && buf_fmt(&b, "\r\nContent-Length: 0\r\nConnection: close\r\n"
                "Cache-Control: no-store\r\nReferrer-Policy: no-referrer\r\n"
                "\r\n")
        && buf_add(&c->out, b.s, b.len);
    buf_free(&b);
    c->state = PC_CLOSING;
    opening = now_ms() + PV_OPENING;
    return ok;
}

/* GET of "what" for the file "rel". */
    static int
answer_get(pconn_T *c, int what, int root, const char *rel, int remote)
{
    char path[PATH_MAX], more[160];
    struct stat st;

    switch (what)
    {
        case 'v':
            return answer_page(c, remote);
        case 'e':
            return start_events(c, root, rel);
        case 'd':
            if (!is_document(rel))
                return answer_error(c, "415 Unsupported Media Type");
            /* Before it is read: when it changes meanwhile the page sees that
             * this is not the last one. */
            snprintf(more, sizeof more, "X-File: ");
            signature(root, rel, more + 8, sizeof more - 16);
            strcat(more, "\r\n");
            if (!real_file(root, rel, path, &st))
                return answer_error(c, "404 Not Found");
            return answer_file(c, path, "text/plain; charset=utf-8", PV_DOC,
                                                                        more);
        case 'f':
            if (image_type(rel) == NULL || !real_file(root, rel, path, &st)
                                                || image_type(path) == NULL)
                return answer_error(c, "404 Not Found");
            /* An SVG that is opened by itself could run scripts. */
            return answer_file(c, path, image_type(path), PV_FILE,
                    "Content-Security-Policy: default-src 'none'; "
                    "style-src 'unsafe-inline'; img-src data:; sandbox\r\n");
    }
    return answer_error(c, "404 Not Found");
}

/* Returns 0 when the connection is to be closed. */
    static int
conn_request(pconn_T *c)
{
    char *req, *end, *p, *query;
    char host[256], origin[256], length[32], path[PATH_MAX];
    size_t n, body = 0;
    int post, root, used = 0;

    if (!buf_add(&c->in, "", 1))
        return 0;
    --c->in.len;
    req = c->in.s + c->in.off;
    end = strstr(req, "\r\n\r\n");
    if (end == NULL)
        return c->in.len - c->in.off < PV_HEAD;
    /* Headers are looked for after a line break, and end before this one. */
    end[2] = '\0';
    header(req, "Host", host, sizeof host);
    header(req, "Origin", origin, sizeof origin);
    header(req, "Content-Length", length, sizeof length);
    end[2] = '\r';
    post = strncmp(req, "POST ", 5) == 0;
    if (!post && strncmp(req, "GET ", 4) != 0)
        return answer_error(c, "405 Method Not Allowed");
    if (!host_ok(host))
        return answer_error(c, "403 Forbidden");
    if (post)
    {
        /* Only the page itself asks for something to be done. */
        if (strncmp(origin, "http://", 7) != 0
                                            || strcmp(origin + 7, host) != 0)
            return answer_error(c, "403 Forbidden");
        body = (size_t)strtoul(length, NULL, 10);
        if (body > PV_BODY)
            return answer_error(c, "413 Content Too Large");
        if (c->in.len - c->in.off < (size_t)(end + 4 - req) + body)
            return 1;
    }

    p = req + (post ? 5 : 4);
    n = strcspn(p, " \r\n");
    if (n >= sizeof path)
        return answer_error(c, "414 URI Too Long");
    memcpy(path, p, n);
    path[n] = '\0';
    query = strchr(path, '?');
    if (query != NULL)
        *query++ = '\0';
    n = strlen(token);
    if (path[0] != '/' || strncmp(path + 1, token, n) != 0
                                                        || path[n + 1] != '/')
        return answer_error(c, "404 Not Found");
    p = path + n + 2;
    if (post)
        return strcmp(p, "color") == 0 ? start_color(c, end + 4, body)
                                        : answer_error(c, "404 Not Found");
    if (*p == '\0')
        return answer_start(c);
    if (strcmp(p, "mermaid.js") == 0)
    {
        snprintf(path, sizeof path, "%s/mermaid.min.js", page_dir);
        return answer_file(c, path, "text/javascript; charset=utf-8", PV_FILE,
                                                                        "");
    }
    if (p[1] != '/' || sscanf(p + 2, "%d%n", &root, &used) != 1
            || p[2 + used] != '/' || root < 0 || root >= roots_n
            || !unquote(p + 3 + used))
        return answer_error(c, "404 Not Found");
    return answer_get(c, *p, root, p + 3 + used,
                            query != NULL && strcmp(query, "remote=1") == 0);
}

/* Returns 0 when the connection is to be closed. */
    static int
conn_read(pconn_T *c)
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
        if (c->state != PC_HTTP)
            c->in.off = c->in.len;
        else if (!conn_request(c))
            return 0;
    }
}

    static void
conn_accept(void)
{
    int fd;

    while ((fd = accept(net_fd, NULL, NULL)) >= 0)
    {
        pconn_T *c, *to = NULL;

        /* A free place, or that of the oldest one that is not a page. */
        for (c = pconns; c < pconns + PV_CONN; ++c)
            if (c->state == PC_FREE)
            {
                to = c;
                break;
            }
            else if (c->state != PC_EVENTS
                                    && (to == NULL || c->since < to->since))
                to = c;
        if (to == NULL)
        {
            close(fd);
            continue;
        }
        conn_close(to);
        fd_setup(fd);
        to->fd = fd;
        to->state = PC_HTTP;
        to->since = now_ms();
    }
}

/*
 * The editor {{{1
 */
    static void
set_root(const char *dir)
{
    char real[PATH_MAX];
    int i;

    cur_root = -1;
    if (realpath(dir, real) == NULL)
        return;
    for (i = 0; i < roots_n && strcmp(roots[i], real) != 0; ++i)
        ;
    if (i == roots_n)
    {
        if (roots_n == PV_ROOTS)
            return;
        roots[i] = strdup(real);
        if (roots[i] == NULL)
            return;
        ++roots_n;
    }
    cur_root = i;
}

/* Show "rel": in a page that has it already, or else in the page that was
 * opened last. */
    static void
show(const char *rel)
{
    pconn_T *c, *last = NULL;
    char text[16];
    int n = pages_open();
    buf_T b;

    free(cur_rel);
    cur_rel = cur_root < 0 ? NULL : strdup(rel);
    if (cur_rel == NULL)
    {
        tell("FAIL", "This file cannot be shown.");
        return;
    }
    FOR_PCONNS(c)
        if (c->state == PC_EVENTS)
        {
            if (c->root == cur_root && strcmp(c->rel, rel) == 0)
                break;
            if (last == NULL || c->since > last->since)
                last = c;
        }
    /* "c" is past the end when the loop did not find it. */
    if (c == pconns + PV_CONN && last != NULL)
    {
        memset(&b, 0, sizeof b);
        if (buf_fmt(&b, "/%s/v/%d/", token, cur_root) && add_quoted(&b, rel)
                                                    && buf_add(&b, "", 1)
                                            && send_event(last, "go", b.s))
            opening = now_ms() + PV_OPENING;
        buf_free(&b);
    }
    /* A browser that is being started goes to the last file by itself. */
    if (n == 0 && now_ms() < opening)
        n = 1;
    if (n == 0)
    {
        opening = now_ms() + PV_OPENING;
        was_open = 0;
        left_at = now_ms();
    }
    snprintf(text, sizeof text, "%d", n);
    tell("SHOWN", text);
}

/* Returns 0 when the editor is gone. */
    static int
editor_read(void)
{
    char *nl;
    ssize_t n;

    if (!buf_room(&editor_in, 16384))
        return 0;
    n = read(0, editor_in.s + editor_in.len, 16384);
    if (n < 0 && (errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK))
        return 1;
    if (n <= 0)
        return 0;
    editor_in.len += (size_t)n;
    while ((nl = memchr(editor_in.s + editor_in.off, '\n',
                                    editor_in.len - editor_in.off)) != NULL)
    {
        char *s = editor_in.s + editor_in.off;

        *nl = '\0';
        editor_in.off = (size_t)(nl + 1 - editor_in.s);
        if (strncmp(s, "ROOT ", 5) == 0)
            set_root(s + 5);
        else if (strncmp(s, "SHOW ", 5) == 0)
            show(s + 5);
    }
    return 1;
}

/*
 * The main loop {{{1
 */

/* Returns how long there can still be no page, in ms. */
    static int
time_left(void)
{
    const char *want = getenv("AVIM_PREVIEW_WAIT");     /* for the tests */
    long long wait = want != NULL ? atoi(want) : was_open ? PV_LEFT : PV_NEVER;

    wait -= now_ms() - left_at;
    return wait < 0 ? 0 : (int)wait;
}

    static void
serve(void)
{
    struct pollfd fds[2 + PV_CONN * 2];
    pconn_T *c;

    while (!stopping)
    {
        int wait, i;

        if (pages_open() > 0)
            wait = look_at_files();
        else if ((wait = time_left()) == 0)
            return;
        /* A request that does not come is noticed too. */
        if (wait > 1000)
            wait = 1000;
        fds[0].fd = 0;
        fds[0].events = POLLIN;
        fds[1].fd = net_fd;
        fds[1].events = POLLIN;
        for (i = 0; i < PV_CONN; ++i)
        {
            c = &pconns[i];
            if ((c->state == PC_HTTP || c->state == PC_CLOSING)
                            && buf_empty(&c->out)
                            && now_ms() - c->since > PV_REQUEST)
                conn_close(c);
            fds[2 + i * 2].fd = c->state == PC_FREE ? -1 : c->fd;
            fds[2 + i * 2].events = (short)(POLLIN
                                        | (buf_empty(&c->out) ? 0 : POLLOUT));
            fds[3 + i * 2].fd = c->state == PC_COLOR ? c->color_fd : -1;
            fds[3 + i * 2].events = POLLIN;
        }
        for (i = 0; i < 2 + PV_CONN * 2; ++i)
            fds[i].revents = 0;
        if (poll(fds, 2 + PV_CONN * 2, wait) < 0)
        {
            if (errno == EINTR)
                continue;
            return;
        }
        for (i = 0; i < PV_CONN; ++i)
        {
            c = &pconns[i];
            if (c->state == PC_FREE)
                continue;
            if (((fds[2 + i * 2].revents & (POLLIN | POLLHUP | POLLERR)) != 0
                                                        && !conn_read(c))
                    || (fds[3 + i * 2].revents != 0 && !read_color(c)))
            {
                conn_close(c);
                continue;
            }
            if (!buf_flush(&c->out, c->fd))
                conn_close(c);
            else if (c->state == PC_CLOSING && buf_empty(&c->out))
            {
                /* Closing with something unread would throw the answer away
                 * on the way.  The browser closes it then. */
                (void)shutdown(c->fd, SHUT_WR);
            }
        }
        if (fds[1].revents != 0)
            conn_accept();
        if (fds[0].revents != 0 && !editor_read())
            stopping = 1;
        /* What the editor wanted goes out at once. */
        FOR_PCONNS(c)
            if (!buf_flush(&c->out, c->fd))
                conn_close(c);
    }
}

    int
avimpreview_wanted(int argc, char **argv)
{
    return argc == 2 && strcmp(argv[1], "--avim-preview") == 0;
}

/*
 * Run the server, this does not return.  The editor is on stdin and stdout.
 */
    void
avimpreview_run(const char *exe)
{
    unsigned char raw[16];
    char url[128];
    pconn_T *c;

    signal(SIGPIPE, SIG_IGN);
    signal(SIGCHLD, SIG_IGN);
    for (c = pconns; c < pconns + PV_CONN; ++c)
        c->fd = c->color_fd = -1;
    program = exe;
    page_dir = getenv("AVIM_PREVIEW_DIR");
    if (page_dir == NULL || strlen(page_dir) > PATH_MAX - 32 || !load_page())
    {
        tell("FAIL", "The files of the preview cannot be read.");
        exit(1);
    }
    net_fd = open_port(INADDR_LOOPBACK, 0);
    if (net_fd < 0 || !random_bytes(raw, sizeof raw))
    {
        tell("FAIL", "The preview cannot open a port.");
        exit(1);
    }
    base64(raw, sizeof raw, token, 1);
    left_at = now_ms();
    snprintf(url, sizeof url, "http://127.0.0.1:%d/%s/", port_of(net_fd),
                                                                    token);
    tell("URL", url);
    serve();
    FOR_PCONNS(c)
        if (c->state == PC_EVENTS && send_event(c, "end", ""))
            (void)buf_flush(&c->out, c->fd);
    exit(0);
}

#else /* _WIN32 */

    int
avimpreview_wanted(int argc, char **argv)
{
    (void)argc;
    (void)argv;
    return 0;
}

    void
avimpreview_run(const char *exe)
{
    (void)exe;
    exit(1);
}

#endif
