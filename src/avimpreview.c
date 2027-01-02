/* vi:set ts=8 sts=4 sw=4 et:
 *
 * aVim preview server.
 *
 * ":preview" makes the editor start this process, as a job.  It serves a page
 * that shows a Markdown, Mermaid or HTML file, to a browser on this computer.
 * The page does the work: it gets the text of the file and renders it, see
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
 *     s  where the page finds an HTML file, see below
 *
 * An HTML file is shown as it is, in a frame of the page.  It can run scripts,
 * thus it comes from another port, which is another site for the browser: it
 * cannot reach the page, nor the documents.  The addresses there are
 * /tab token/path, where each page that is open has a token of its own.  That
 * tells which files the page uses, a change in one of them is an event too.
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

#define PV_CONN     64              /* connections */
#define PV_ROOTS    32              /* directories of projects */
#define PV_TABS     16              /* pages with an HTML file */
#define PV_USED     256             /* files that such a page uses */
#define PV_PART     (8 * 1024 * 1024)   /* most of a video at a time */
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

/* A file that a page shows or uses. */
typedef struct
{
    char        *rel;
    char        sig[96];            /* what the page knows about the file */
    char        seen[96];           /* what was seen last */
    long long   seen_at;
} pfile_T;

/* A page with an HTML file. */
typedef struct
{
    char        token[32];          /* empty when this is free */
    int         root;
    char        *rel;               /* the HTML file that was asked for last */
    char        *dir;               /* hidden directory that it is in, or "" */
    long long   since;
    pfile_T     used[PV_USED];
    int         used_n;
    int         used_next;          /* the one to forget when it is full */
} ptab_T;

typedef struct
{
    int         fd;
    int         state;
    int         site;               /* came to the port for HTML files */
    long long   since;
    buf_T       in;
    buf_T       out;
    int         root;               /* the document that a page shows */
    pfile_T     file;
    ptab_T      *tab;               /* when that is an HTML file */
    int         color_fd;           /* output of the child */
    buf_T       color;
} pconn_T;

static pconn_T  pconns[PV_CONN];
static char     *roots[PV_ROOTS];   /* real paths */
static int      roots_n;
static int      cur_root = -1;      /* what the editor wants to show */
static char     *cur_rel;
static int      net_fd = -1;
static int      site_fd = -1;       /* for HTML files, when there was one */
static ptab_T   tabs[PV_TABS];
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

/* With is_html(): the same files as SUPPORTED in autoload/avim/preview.vim. */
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

    static int
is_html(const char *path)
{
    return strcasecmp(extension(path), "html") == 0
                                    || strcasecmp(extension(path), "htm") == 0;
}

typedef const char *ptype_T[2];     /* extension and type */

    static const char *
type_in(const ptype_T *types, const char *path)
{
    int i;

    for (i = 0; types[i][0] != NULL; ++i)
        if (strcasecmp(extension(path), types[i][0]) == 0)
            return types[i][1];
    return NULL;
}

/* NULL when it is not an image.  Nothing else is served for a document. */
    static const char *
image_type(const char *path)
{
    static const ptype_T types[] = {
        {"png", "image/png"}, {"jpg", "image/jpeg"}, {"jpeg", "image/jpeg"},
        {"gif", "image/gif"}, {"svg", "image/svg+xml"},
        {"webp", "image/webp"}, {"avif", "image/avif"}, {"bmp", "image/bmp"},
        {"apng", "image/apng"}, {"ico", "image/x-icon"}, {NULL, NULL}
    };

    return type_in(types, path);
}

/* What an HTML file can use.  NULL for everything else. */
    static const char *
site_type(const char *path)
{
    static const ptype_T types[] = {
        {"html", "text/html"}, {"htm", "text/html"},
        {"css", "text/css"},
        {"js", "text/javascript; charset=utf-8"},
        {"mjs", "text/javascript; charset=utf-8"},
        {"json", "application/json"}, {"map", "application/json"},
        {"geojson", "application/geo+json"},
        {"webmanifest", "application/manifest+json"},
        {"wasm", "application/wasm"}, {"xml", "application/xml"},
        {"txt", "text/plain; charset=utf-8"},
        {"csv", "text/csv; charset=utf-8"},
        {"tsv", "text/tab-separated-values; charset=utf-8"},
        {"vtt", "text/vtt"}, {"pdf", "application/pdf"},
        {"woff2", "font/woff2"}, {"woff", "font/woff"}, {"ttf", "font/ttf"},
        {"otf", "font/otf"}, {"eot", "application/vnd.ms-fontobject"},
        {"mp4", "video/mp4"}, {"m4v", "video/mp4"}, {"webm", "video/webm"},
        {"ogv", "video/ogg"}, {"mov", "video/quicktime"},
        {"mp3", "audio/mpeg"}, {"m4a", "audio/mp4"}, {"aac", "audio/aac"},
        {"ogg", "audio/ogg"}, {"oga", "audio/ogg"}, {"opus", "audio/ogg"},
        {"wav", "audio/wav"}, {"flac", "audio/flac"},
        {"glb", "model/gltf-binary"}, {"gltf", "model/gltf+json"},
        {"bin", "application/octet-stream"}, {NULL, NULL}
    };
    const char *type = image_type(path);

    return type != NULL ? type : type_in(types, path);
}

/* Whether a part of the path starts with a dot. */
    static int
is_hidden(const char *path)
{
    return *path == '.' || strstr(path, "/.") != NULL;
}

/*
 * What "rel" in "root" is, with all links followed.  Returns 0 when it is not
 * there, or is not below the directory.
 */
    static int
real_path(int root, const char *rel, char *out, struct stat *st)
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
                                                        && stat(out, st) == 0;
}

/* The same, only for a file. */
    static int
real_file(int root, const char *rel, char *out, struct stat *st)
{
    return real_path(root, rel, out, st) && S_ISREG(st->st_mode);
}

/* Something that is different when the file changed, "" when it is gone. */
    static void
signature(int root, const char *rel, char *out, size_t size)
{
    char path[PATH_MAX];
    struct stat st;

    *out = '\0';
    if ((!is_document(rel) && site_type(rel) == NULL)
                                        || !real_file(root, rel, path, &st))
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
    free(c->file.rel);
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
        /* What an HTML file asks for tells where it comes from, but another
         * site does not get the token. */
        && buf_fmt(&c->out, "Connection: close\r\nCache-Control: no-store\r\n"
                "Referrer-Policy: %s\r\n"
                "Cross-Origin-Resource-Policy: same-origin\r\n"
                "X-Content-Type-Options: nosniff\r\n",
                c->site ? "strict-origin-when-cross-origin" : "no-referrer")
        && buf_add(&c->out, more, strlen(more))
        && buf_add(&c->out, "\r\n", 2);
}

    static int
answer_error(pconn_T *c, const char *status)
{
    return answer(c, status, "text/plain", 0, "");
}

/* Have the port for HTML files.  Returns 0 when there is none.  The one after
 * the port of the page, if possible: easy to guess for a tunnel. */
    static int
site_open(void)
{
    if (site_fd < 0)
        site_fd = open_port(INADDR_LOOPBACK, port_of(net_fd) + 1);
    if (site_fd < 0)
        site_fd = open_port(INADDR_LOOPBACK, 0);
    return site_fd >= 0;
}

    static int
answer_page(pconn_T *c, int html, int remote)
{
    char more[640], frame[120] = "";

    if (html)
    {
        if (!site_open())
            return answer_error(c, "500 Internal Server Error");
        snprintf(frame, sizeof frame, "frame-src http://127.0.0.1:%d "
                "http://localhost:%d; ", port_of(site_fd), port_of(site_fd));
    }

    /* What a document asks for is never loaded from the network, unless the
     * reader wants to see these images. */
    snprintf(more, sizeof more, "Content-Security-Policy: default-src 'none'; "
            "script-src 'nonce-%s'; style-src 'unsafe-inline'; "
            "img-src 'self' data:%s; connect-src 'self'; %sbase-uri 'none'; "
            "form-action 'none'; frame-ancestors 'none'\r\n",
            nonce, remote ? " https: http:" : "", frame);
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

/* The page knows what "f" is like now. */
    static void
file_known(pfile_T *f, int root)
{
    signature(root, f->rel, f->sig, sizeof f->sig);
    strcpy(f->seen, f->sig);
    f->seen_at = now_ms();
}

/* A page that shows "rel" is open.  It hears at once what the file is like, so
 * a change between loading it and this is not missed.  "tab" is NULL, or has
 * the files that the page uses, it hears of these when they changed since. */
    static int
start_events(pconn_T *c, int root, const char *rel, ptab_T *tab)
{
    c->file.rel = strdup(rel);
    if (c->file.rel == NULL)
        return 0;
    c->root = root;
    c->tab = tab;
    c->state = PC_EVENTS;
    was_open = 1;
    opening = 0;
    file_known(&c->file, root);
    return buf_fmt(&c->out, "HTTP/1.1 200 OK\r\n"
                "Content-Type: text/event-stream\r\nConnection: close\r\n"
                "Cache-Control: no-store\r\n"
                "X-Content-Type-Options: nosniff\r\n\r\nretry: 1000\n\n")
        && send_event(c, c->file.sig[0] == '\0' ? "gone" : "file",
                                            tab != NULL ? "" : c->file.sig);
}

/*
 * Look whether "f" changed.  That is only so when it was the same twice: it may
 * still be written.  An editor can also remove a file and put a new one in its
 * place.  Makes "next" shorter when it has to be looked at again soon.
 */
    static int
file_changed(pfile_T *f, int root, long long now, int *next)
{
    char sig[sizeof f->sig];

    signature(root, f->rel, sig, sizeof sig);
    if (strcmp(sig, f->seen) != 0)
    {
        strcpy(f->seen, sig);
        f->seen_at = now;
    }
    if (strcmp(sig, f->sig) == 0)
        return 0;
    *next = PV_SETTLE;
    if (now - f->seen_at < (sig[0] == '\0' ? PV_GONE : PV_SETTLE))
        return 0;
    strcpy(f->sig, sig);
    return 1;
}

/* Look at the files of the pages.  Returns when to look again, in ms. */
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
        int ok = 1;
        int i;

        if (c->state != PC_EVENTS)
            continue;
        if (c->tab == NULL)
        {
            if (file_changed(&c->file, c->root, now, &next))
                ok = send_event(c, c->file.sig[0] == '\0' ? "gone" : "file",
                                                                c->file.sig);
        }
        else
            for (i = 0; ok && i < c->tab->used_n; ++i)
            {
                pfile_T *f = &c->tab->used[i];

                if (file_changed(f, c->root, now, &next))
                    ok = send_event(c, f->sig[0] == '\0' ? "gone" : "file",
                                                                    f->rel);
            }
        if (!ok)
            conn_close(c);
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

/*
 * HTML files {{{1
 */

/* The page that has the token at the start of "s", NULL when there is none. */
    static ptab_T *
tab_find(const char *s)
{
    int i;

    for (i = 0; i < PV_TABS; ++i)
    {
        size_t n = strlen(tabs[i].token);

        if (n > 0 && strncmp(s, tabs[i].token, n) == 0
                            && (s[n] == '/' || s[n] == '\0' || s[n] == ';'))
            return &tabs[i];
    }
    return NULL;
}

/* Whether the page of "tab" cannot have "rel".  When it is in a hidden directory
 * itself, it can use what is there. */
    static int
tab_hidden(const ptab_T *tab, const char *rel)
{
    size_t n = strlen(tab->dir);

    return is_hidden(strncmp(rel, tab->dir, n) == 0 ? rel + n : rel);
}

/* The page of "tab" uses the file "rel", or wants to. */
    static void
tab_uses(ptab_T *tab, const char *rel)
{
    pfile_T *f;
    int i;

    for (i = 0; i < tab->used_n && strcmp(tab->used[i].rel, rel) != 0; ++i)
        ;
    f = &tab->used[i];
    if (i == tab->used_n)
    {
        char *copy = strdup(rel);

        if (copy == NULL)
            return;
        if (tab->used_n < PV_USED)
            ++tab->used_n;
        else
        {
            f = &tab->used[tab->used_next];
            tab->used_next = (tab->used_next + 1) % PV_USED;
            free(f->rel);
        }
        f->rel = copy;
    }
    file_known(f, tab->root);
}

/* A page is going to show the HTML file "rel": tell it the port, the token and
 * whether the file is there. */
    static int
answer_site(pconn_T *c, int root, const char *rel)
{
    unsigned char raw[16];
    char text[80], path[PATH_MAX];
    struct stat st;
    ptab_T *tab = NULL;
    pconn_T *o;
    char *p;
    int i;

    for (i = 0; i < PV_TABS; ++i)
    {
        int busy = 0;

        FOR_PCONNS(o)
            if (o->state == PC_EVENTS && o->tab == &tabs[i])
                busy = 1;
        if (!busy && (tab == NULL || tabs[i].since < tab->since))
            tab = &tabs[i];
    }
    if (!is_html(rel))
        return answer_error(c, "415 Unsupported Media Type");
    if (tab == NULL || !site_open() || !random_bytes(raw, sizeof raw))
        return answer_error(c, "503 Service Unavailable");
    for (i = 0; i < tab->used_n; ++i)
        free(tab->used[i].rel);
    free(tab->rel);
    free(tab->dir);
    memset(tab, 0, sizeof *tab);
    tab->rel = strdup(rel);
    tab->dir = strdup(rel);
    if (tab->rel == NULL || tab->dir == NULL)
    {
        /* Free, without a token. */
        free(tab->rel);
        free(tab->dir);
        tab->rel = tab->dir = NULL;
        return answer_error(c, "503 Service Unavailable");
    }
    base64(raw, sizeof raw, tab->token, 1);
    tab->root = root;
    /* Up to the last directory that is hidden. */
    while ((p = strrchr(tab->dir, '/')) != NULL)
    {
        *p = '\0';
        if (strrchr(tab->dir, '/') != NULL ? strrchr(tab->dir, '/')[1] == '.'
                                                        : *tab->dir == '.')
        {
            strcpy(p, "/");
            break;
        }
    }
    if (p == NULL)
        *tab->dir = '\0';
    tab->since = now_ms();
    tab_uses(tab, rel);
    snprintf(text, sizeof text, "%d %s %d", port_of(site_fd), tab->token,
                                        real_file(root, rel, path, &st));
    return answer(c, "200 OK", "text/plain", strlen(text), "")
                                    && buf_add(&c->out, text, strlen(text));
}

/* Skip "<name ...>", returns NULL when it is not there. */
    static char *
skip_tag(char *p, const char *name)
{
    size_t n = strlen(name);
    int quote = 0;

    if (*p != '<' || strncasecmp(p + 1, name, n) != 0
                                        || strchr(" \t\r\n/>", p[n + 1]) == NULL
                                        || p[n + 1] == '\0')
        return NULL;
    for (p += n + 1; *p != '\0'; ++p)
        if (quote != 0)
            quote = *p == quote ? 0 : quote;
        else if (*p == '"' || *p == '\'')
            quote = *p;
        else if (*p == '>')
            return p + 1;
    return NULL;
}

/*
 * Where the script goes in an HTML file: as early as possible, but after what
 * has to be first.  The text ends in a NUL.
 */
    static size_t
script_place(char *s)
{
    static const char *const names[] = {"!doctype", "html", "head", NULL};
    char *p = s, *at;
    int i = 0;

    if (strncmp(p, "\xef\xbb\xbf", 3) == 0)
        p += 3;
    at = p;
    for (;;)
    {
        char *next = NULL;

        p += strspn(p, " \t\r\n\f");
        if (strncmp(p, "<!--", 4) == 0 && (next = strstr(p + 4, "-->")) != NULL)
        {
            p = next + 3;
            continue;
        }
        if (strncmp(p, "<?", 2) == 0 && (next = strchr(p, '>')) != NULL)
        {
            at = p = next + 1;
            continue;
        }
        while (names[i] != NULL && (next = skip_tag(p, names[i])) == NULL)
            ++i;
        if (next == NULL)
            return (size_t)(at - s);
        at = p = next;
        ++i;
    }
}

/* The HTML file "path", NULL when it is not there, with the script in it that
 * tells the page about it. */
    static int
answer_html(pconn_T *c, ptab_T *tab, const char *path)
{
    static const char script[] = "<script src=\"/%s/.avim\"></script>";
    static const char missing[] = "<!DOCTYPE html><title>Not found</title>"
                                        "<p>This file does not exist.</p>\n";
    char tag[80], more[320];
    const char *type = "text/html; charset=utf-8";
    buf_T b;
    size_t at, i;
    int n, ok;

    memset(&b, 0, sizeof b);
    if (path == NULL)
        ok = buf_add(&b, missing, sizeof missing);
    else
        ok = read_file(path, &b, PV_DOC) && buf_add(&b, "", 1);
    if (!ok)
    {
        ok = answer_error(c, b.len >= PV_DOC ? "413 Content Too Large"
                                                        : "404 Not Found");
        buf_free(&b);
        return ok;
    }
    --b.len;
    n = snprintf(tag, sizeof tag, script, tab->token);
    /* It can say what its encoding is, near the start. */
    for (i = 0; i < b.len && i < 1024; ++i)
        if (strncasecmp(b.s + i, "<meta", 5) == 0)
            while (i < b.len && b.s[i] != '>')
                if (strncasecmp(b.s + i++, "charset", 7) == 0)
                    type = "text/html";
    if (b.len > 1 && (memcmp(b.s, "\xff\xfe", 2) == 0
                                        || memcmp(b.s, "\xfe\xff", 2) == 0))
    {
        /* UTF-16, where the script does not fit. */
        type = "text/html";
        n = 0;
    }
    at = n == 0 ? 0 : script_place(b.s);
    /* Strict: only what comes from this computer has the cookie.  It is for
     * addresses that start with a slash. */
    snprintf(more, sizeof more, "Set-Cookie: avim_preview_%d=%s; Path=/; "
            "Max-Age=86400; HttpOnly; SameSite=Strict\r\n"
            "Content-Security-Policy: frame-ancestors http://127.0.0.1:* "
            "http://localhost:*\r\n", port_of(site_fd), tab->token);
    ok = answer(c, path == NULL ? "404 Not Found" : "200 OK", type,
                                                    b.len + (size_t)n, more)
        && buf_add(&c->out, b.s, at) && buf_add(&c->out, tag, (size_t)n)
        && buf_add(&c->out, b.s + at, b.len - at);
    buf_free(&b);
    return ok;
}

/* Answer with the part "range" of the file "path": a video is asked for in
 * parts, and Safari only plays it then. */
    static int
answer_part(pconn_T *c, const char *path, const char *type, const char *range,
        long long size)
{
    char more[120];
    long long from = -1, last = size - 1;
    size_t len;
    int fd, ok;

    if (sscanf(range, "bytes=%lld-%lld", &from, &last) < 1)
        return answer_error(c, "400 Bad Request");
    if (from < 0)
    {
        /* "-5" is the last five. */
        from = size + from < 0 ? 0 : size + from;
        last = size - 1;
    }
    if (from >= size || last < from)
    {
        snprintf(more, sizeof more, "Content-Range: bytes */%lld\r\n", size);
        return answer(c, "416 Range Not Satisfiable", type, 0, more);
    }
    if (last >= size)
        last = size - 1;
    if (last - from >= PV_PART)
        last = from + PV_PART - 1;
    len = (size_t)(last - from + 1);
    snprintf(more, sizeof more, "Content-Range: bytes %lld-%lld/%lld\r\n"
                                "Accept-Ranges: bytes\r\n", from, last, size);
    fd = open(path, O_RDONLY | O_CLOEXEC);
    ok = fd >= 0 && answer(c, "206 Partial Content", type, len, more)
                                                && buf_room(&c->out, len);
    while (ok && len > 0)
    {
        ssize_t n = pread(fd, c->out.s + c->out.len, len, (off_t)from);

        if (n < 0 && errno == EINTR)
            continue;
        /* When it got shorter the connection is closed, it was promised. */
        ok = n > 0;
        if (ok)
        {
            c->out.len += (size_t)n;
            from += n;
            len -= (size_t)n;
        }
    }
    if (fd >= 0)
        close(fd);
    return ok;
}

    static int
redirect(pconn_T *c, const ptab_T *tab, const char *rel, const char *query)
{
    c->state = PC_CLOSING;
    return buf_fmt(&c->out, "HTTP/1.1 302 Found\r\nLocation: /%s/",
                                                                tab->token)
        && add_quoted(&c->out, rel)
        && (query == NULL || (buf_add(&c->out, "?", 1)
                                && buf_add(&c->out, query, strlen(query))))
        && buf_fmt(&c->out, "\r\nContent-Length: 0\r\nConnection: close\r\n"
                "Cache-Control: no-store\r\n\r\n");
}

/*
 * "rel" was asked for with a slash at the start.  What that is the top of is
 * not known: look in the directory of the file "from" that wants it, and then
 * in the ones above it.
 */
    static int
answer_absolute(pconn_T *c, ptab_T *tab, const char *from, const char *rel,
        const char *query)
{
    char dir[PATH_MAX], path[PATH_MAX], real[PATH_MAX];
    struct stat st;
    char *slash;

    snprintf(dir, sizeof dir, "%s", from);
    do
    {
        slash = strrchr(dir, '/');
        /* Keep the slash, it is empty at the top. */
        dir[slash == NULL ? 0 : slash - dir + 1] = '\0';
        if ((size_t)snprintf(path, sizeof path, "%s%s", dir, rel)
                                                            < sizeof path)
        {
            if (real_path(tab->root, path, real, &st))
                return redirect(c, tab, path, query);
            /* It can come there. */
            if (site_type(path) != NULL)
                tab_uses(tab, path);
        }
        if (slash != NULL)
            *slash = '\0';
    } while (slash != NULL);
    return answer_error(c, "404 Not Found");
}

/*
 * A request at the port for HTML files.  "path" starts with a slash, "req" is
 * for the headers and ends after them.
 */
    static int
site_request(pconn_T *c, char *path, const char *query, const char *req)
{
    char value[PV_HEAD], from[PATH_MAX], real[PATH_MAX], name[40];
    struct stat st;
    ptab_T *tab = tab_find(path + 1);
    int mine = tab != NULL && path[1 + strlen(tab->token)] == '/';
    size_t n;
    char *rel, *p;

    /* One would stay, and show old files. */
    header(req, "Service-Worker", value, sizeof value);
    if (*value != '\0')
        return answer_error(c, "404 Not Found");

    rel = path + 1;
    *from = '\0';
    if (mine)
        rel += strlen(tab->token) + 1;
    else
    {
        /* The page that it is for is in the address of who asks, or else in
         * the cookie.  Other sites have none of them. */
        header(req, "Referer", value, sizeof value);
        p = strstr(value, "://");
        p = p == NULL ? NULL : strchr(p + 3, '/');
        tab = p == NULL ? NULL : tab_find(p + 1);
        if (tab != NULL && p[1 + strlen(tab->token)] == '/')
        {
            p += strlen(tab->token) + 2;
            p[strcspn(p, "?#")] = '\0';
            if (strlen(p) < sizeof from && unquote(p))
                strcpy(from, p);
        }
        if (tab == NULL)
        {
            snprintf(name, sizeof name, "avim_preview_%d=", port_of(site_fd));
            header(req, "Cookie", value, sizeof value);
            p = strstr(value, name);
            tab = p == NULL ? NULL : tab_find(p + strlen(name));
        }
        if (tab == NULL)
            return answer_error(c, "404 Not Found");
    }
    if (mine && strcmp(rel, ".avim") == 0)
    {
        snprintf(real, sizeof real, "%s/live.js", page_dir);
        return answer_file(c, real, "text/javascript; charset=utf-8", PV_FILE,
                                                                        "");
    }
    n = strlen(rel);
    if (n == 0 || rel[n - 1] == '/')
    {
        if (n + 11 + (size_t)(rel - path) >= PATH_MAX)
            return answer_error(c, "414 URI Too Long");
        strcpy(rel + n, "index.html");
    }
    if (!unquote(rel) || tab_hidden(tab, rel))
        return answer_error(c, "404 Not Found");
    if (!mine)
        return answer_absolute(c, tab, *from != '\0' || tab->rel == NULL ? from
                                                    : tab->rel, rel, query);

    if (is_document(rel))
        /* Only tells the page where the reader went. */
        return answer_html(c, tab, NULL);
    if (site_type(rel) != NULL)
        /* Before it is read, see answer_get(). */
        tab_uses(tab, rel);
    if (!real_path(tab->root, rel, real, &st))
        return is_html(rel) ? answer_html(c, tab, NULL)
                                        : answer_error(c, "404 Not Found");
    if (S_ISDIR(st.st_mode))
    {
        snprintf(from, sizeof from, "%s/", rel);
        return redirect(c, tab, from, query);
    }
    n = strlen(roots[tab->root]);
    if (!S_ISREG(st.st_mode) || site_type(rel) == NULL
                        || site_type(real) == NULL
                        || tab_hidden(tab, real + (n == 1 ? 1 : n + 1)))
        return answer_error(c, "404 Not Found");
    if (is_html(rel) && is_html(real))
    {
        p = strdup(rel);
        if (p != NULL)
        {
            free(tab->rel);
            tab->rel = p;
        }
        return answer_html(c, tab, real);
    }
    header(req, "Range", value, sizeof value);
    if (strncmp(value, "bytes=", 6) == 0 && strchr(value, ',') == NULL)
        return answer_part(c, real, site_type(rel), value,
                                                    (long long)st.st_size);
    return answer_file(c, real, site_type(rel), PV_FILE,
                                                "Accept-Ranges: bytes\r\n");
}

/*
 * Requests, continued {{{1
 */

/* GET of "what" for the file "rel". */
    static int
answer_get(pconn_T *c, int what, int root, const char *rel, const char *query)
{
    char path[PATH_MAX], more[160];
    struct stat st;

    switch (what)
    {
        case 'v':
            return answer_page(c, is_html(rel), query != NULL
                                            && strcmp(query, "remote=1") == 0);
        case 's':
            return answer_site(c, root, rel);
        case 'e':
            if (query != NULL && strncmp(query, "tab=", 4) == 0)
            {
                ptab_T *tab = tab_find(query + 4);

                if (tab == NULL || tab->root != root || !is_html(rel))
                    return answer_error(c, "404 Not Found");
                return start_events(c, root, rel, tab);
            }
            return start_events(c, root, rel, NULL);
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
    if (post && c->site)
        return answer_error(c, "405 Method Not Allowed");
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
    if (c->site)
    {
        int ok;

        if (path[0] != '/')
            return answer_error(c, "404 Not Found");
        end[2] = '\0';
        ok = site_request(c, path, query, req);
        end[2] = '\r';
        return ok;
    }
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
    return answer_get(c, *p, root, p + 3 + used, query);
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
conn_accept(int from)
{
    int fd;

    while ((fd = accept(from, NULL, NULL)) >= 0)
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
        to->site = from == site_fd;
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
            if (c->root == cur_root && strcmp(c->file.rel, rel) == 0)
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
    struct pollfd fds[3 + PV_CONN * 2];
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
        fds[2].fd = site_fd;
        fds[2].events = POLLIN;
        for (i = 0; i < PV_CONN; ++i)
        {
            c = &pconns[i];
            if ((c->state == PC_HTTP || c->state == PC_CLOSING)
                            && buf_empty(&c->out)
                            && now_ms() - c->since > PV_REQUEST)
                conn_close(c);
            fds[3 + i * 2].fd = c->state == PC_FREE ? -1 : c->fd;
            fds[3 + i * 2].events = (short)(POLLIN
                                        | (buf_empty(&c->out) ? 0 : POLLOUT));
            fds[4 + i * 2].fd = c->state == PC_COLOR ? c->color_fd : -1;
            fds[4 + i * 2].events = POLLIN;
        }
        for (i = 0; i < 3 + PV_CONN * 2; ++i)
            fds[i].revents = 0;
        if (poll(fds, 3 + PV_CONN * 2, wait) < 0)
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
            if (((fds[3 + i * 2].revents & (POLLIN | POLLHUP | POLLERR)) != 0
                                                        && !conn_read(c))
                    || (fds[4 + i * 2].revents != 0 && !read_color(c)))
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
            conn_accept(net_fd);
        if (fds[2].revents != 0)
            conn_accept(site_fd);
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
