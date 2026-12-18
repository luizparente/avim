/* vi:set ts=8 sts=4 sw=4 noet:
 *
 * aVim session parent.
 *
 * The process the user starts owns the host terminal and a table of sessions.
 * Every session, including Session 1, is a child on its own pty with one
 * reader thread.  The thread always drains that pty, so a background agent
 * cannot fill the pipe and stall.  The main thread copies bytes to the host
 * only for the attached session.  It does not parse a screen and it does not
 * wake on a timer: a full frame comes from the child when it is shown.
 *
 * A stuck child blocks only its own thread.  The others keep draining.
 *
 * The parent owns the host's alternate screen.  It enters that screen once
 * and leaves it once, on the way out.  Copies of a child drop the enter and
 * leave sequences, so one session quitting cannot paint the shell's screen.
 *
 * A later session loses its worktree only when it is closed on purpose:
 * :closesession, :qa, :qall, :quitall, :wqa or :xa, with or without !,
 * after the user confirms.  Session 1 is the directory aVim was started
 * in, and that directory stays.  A crash, a signal or a closed terminal
 * stops the processes and leaves later worktrees on disk.  The next
 * start asks whether to restore them.  Answering No removes those later
 * worktrees.
 */

#define _GNU_SOURCE

#include "avimsup.h"

#include <ctype.h>
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#ifndef _WIN32
# include <dirent.h>
#endif

#ifdef _WIN32
# ifndef _WIN32_WINNT
#  define _WIN32_WINNT 0x0600
# endif
# define WIN32_LEAN_AND_MEAN
# include <winsock2.h>
# include <ws2tcpip.h>
# include <windows.h>
# include <wincrypt.h>
# include <process.h>
# ifdef _MSC_VER
#  pragma comment(lib, "ws2_32.lib")
# endif
typedef SOCKET		sup_fd_T;
typedef HANDLE		sup_thr_T;
typedef LONG		sup_atom_T;
# define SUP_FD_NONE	((SOCKET)INVALID_SOCKET)
#else
# include <fcntl.h>
# include <poll.h>
# include <pthread.h>
# include <signal.h>
# ifdef __APPLE__
#  include <stdint.h>
#  include <mach-o/dyld.h>
# endif
# include <sys/ioctl.h>
# include <sys/socket.h>
# include <sys/stat.h>
# include <sys/wait.h>
# include <termios.h>
# include <unistd.h>
# include <arpa/inet.h>
# include <netinet/in.h>
# include <netinet/tcp.h>
typedef int		sup_fd_T;
typedef pthread_t	sup_thr_T;
typedef int		sup_atom_T;
# define SUP_FD_NONE	(-1)
#endif

#define SUP_MAX		32
#define SUP_RING	(256 * 1024)
#define SUP_READ	(64 * 1024)
#define SUP_PATH	4096
#define SUP_TABLE	(256 * 1024)
#define SUP_LINK	(SUP_MAX + 4)

/* Light colors that stay readable on #16181d.  The same list is in
 * runtime/autoload/avim/colors.vim.  Session 1 is not given one. */
static const char *sup_accents[] = {
    "#61afef", "#e5c07b", "#c678dd", "#56b6c2",
    "#e06c75", "#d19a66", "#98c379", "#8174d8",
    NULL
};

#ifdef _WIN32
typedef struct {
    sup_atom_T	forward;
    sup_atom_T	stop;
    sup_atom_T	eof_flag;
    CRITICAL_SECTION	mu;
    CONDITION_VARIABLE	space;
    HANDLE	proc;
    HANDLE	job;
    HANDLE	in_write;
    HANDLE	out_read;
    HPCON	conpty;
    sup_thr_T	thread;
} sup_plat_T;
#else
typedef struct {
    sup_atom_T	forward;
    sup_atom_T	stop;
    sup_atom_T	eof_flag;
    pthread_mutex_t	mu;
    pthread_cond_t	space;
    pid_t	pid;
    int		master;
    sup_thr_T	thread;
} sup_plat_T;
#endif

typedef struct {
    int		id;
    int		alive;
    int		closing;
    int		thread_live;
    int		link;			/* index into links, -1 if none */
    char	name[32];
    char	accent[16];
    char	worktree[SUP_PATH];
    char	branch[64];
    char	*ring;
    size_t	head;
    size_t	len;
    int		wake_posted;
    sup_plat_T	p;
} sup_sess_T;

typedef struct {
    sup_fd_T	fd;
    int		idx;			/* session slot, -1 until HELLO */
    int		used;
    char	in[2048];
    size_t	in_len;
    char	*out;
    size_t	out_off;
    size_t	out_len;
    int		need_table;
    int		need_stale;
    char	err[512];
    size_t	err_len;
} sup_link_T;

enum {
    JOB_ADD = 1,
    JOB_REMOVE = 2,
    JOB_ADOPT = 3
};

/* Worktrees left on disk when a previous parent was killed.  Session 1 asks
 * once, at startup, whether to restore them.  pending keeps the id reserved
 * until the worktree is running again or the remove has finished. */
typedef struct {
    int		id;
    int		pending;
    char	path[SUP_PATH];
    char	branch[64];
} stale_T;

static stale_T	stale[SUP_MAX];
static int	stale_n;
static int	stale_answered;
static char	stale_msg[8192];

typedef struct {
    int		kind;
    int		req_id;
    int		new_id;
    char	cwd[SUP_PATH];
    char	path[SUP_PATH];
    char	branch[64];
    char	accent[16];
    char	main_root[SUP_PATH];
    char	err[512];
    int		ok;
} sup_job_T;

static sup_sess_T	sess[SUP_MAX];
static sup_link_T	links[SUP_LINK];
static sup_job_T	job;
static sup_job_T	jobq[SUP_MAX];
static int		job_live;
static int		job_threaded;
static int		q_head, q_tail, q_count;
static sup_thr_T	job_thread;

static int		attached_id;
static int		host_rows = 24;
static int		host_cols = 80;
static int		sup_port;
static int		stop_loop;
static int		g_argc;
static char		**g_argv;
static char		exe_path[SUP_PATH];
static char		start_cwd[SUP_PATH];
static char		main_root[SUP_PATH];
static char		token[40];
static char		*table_buf;
static char		git_exe[SUP_PATH];

static char		outbuf[512 * 1024];
static size_t		out_off, out_len;
/* A child enter/leave sequence can split across reads.  Only the attached
 * copy path uses this, and it never grows the byte stream. */
static char		alt_hold[16];
static size_t		alt_len;
static char		inbuf[64 * 1024];
static size_t		in_len;

#ifndef _WIN32
static int		wake_rd = -1, wake_wr = -1;
static int		sig_rd = -1, sig_wr = -1;
static int		job_rd = -1, job_wr = -1;
static int		listen_fd = -1;
static int		raw_on;
static struct termios	raw_orig;
static int		fl_in = -1, fl_out = -1;
#else
static HANDLE		wake_event;
static HANDLE		listen_event;
static sup_fd_T		listen_fd = SUP_FD_NONE;
static HANDLE		con_in;
static DWORD		con_in_mode, con_out_mode;
static int		con_raw;
static HMODULE		conpty_dll;
typedef HRESULT (WINAPI *fn_create_pseudo_console)(COORD, HANDLE, HANDLE, DWORD, HPCON *);
typedef HRESULT (WINAPI *fn_resize_pseudo_console)(HPCON, COORD);
typedef void (WINAPI *fn_close_pseudo_console)(HPCON);
static fn_create_pseudo_console	pCreatePseudoConsole;
static fn_resize_pseudo_console	pResizePseudoConsole;
static fn_close_pseudo_console	pClosePseudoConsole;
#endif

static void sup_broadcast(void);
static void sup_attach(int id, int redraw);
static void sup_note_death(sup_sess_T *s);
static void sup_pump_job(void);
static int sup_spawn(sup_sess_T *s);
static void link_consume(sup_link_T *L);
#ifndef _WIN32
static void kill_pid(pid_t pid, int sig);
#endif
static void host_write_all(const char *s, size_t n);
static void drain_jobs(void);
static void scan_stale(void);
static void write_owner(const char *path);
static void drop_owner(const char *path);
static void stale_drop(int id);
static int spawn_existing(int id, const char *accent, const char *path,
	const char *branch);

/* Atomically published so a reader can drop hidden output without a lock. */
    static int
flag_get(sup_atom_T *p)
{
#ifdef _WIN32
    return (int)InterlockedCompareExchange(p, 0, 0);
#else
    return __atomic_load_n(p, __ATOMIC_ACQUIRE);
#endif
}

    static void
flag_set(sup_atom_T *p, int v)
{
#ifdef _WIN32
    InterlockedExchange(p, (LONG)v);
#else
    __atomic_store_n(p, v, __ATOMIC_RELEASE);
#endif
}

    static void
mu_init(sup_sess_T *s)
{
#ifdef _WIN32
    InitializeCriticalSection(&s->p.mu);
    InitializeConditionVariable(&s->p.space);
#else
    pthread_mutex_init(&s->p.mu, NULL);
    pthread_cond_init(&s->p.space, NULL);
#endif
}

    static void
mu_lock(sup_sess_T *s)
{
#ifdef _WIN32
    EnterCriticalSection(&s->p.mu);
#else
    pthread_mutex_lock(&s->p.mu);
#endif
}

    static void
mu_unlock(sup_sess_T *s)
{
#ifdef _WIN32
    LeaveCriticalSection(&s->p.mu);
#else
    pthread_mutex_unlock(&s->p.mu);
#endif
}

    static void
mu_wait(sup_sess_T *s)
{
#ifdef _WIN32
    SleepConditionVariableCS(&s->p.space, &s->p.mu, INFINITE);
#else
    pthread_cond_wait(&s->p.space, &s->p.mu);
#endif
}

    static void
mu_broadcast(sup_sess_T *s)
{
#ifdef _WIN32
    WakeAllConditionVariable(&s->p.space);
#else
    pthread_cond_broadcast(&s->p.space);
#endif
}

    static void
sup_wake(void)
{
#ifdef _WIN32
    SetEvent(wake_event);
#else
    char	b = 1;

    if (wake_wr >= 0 && write(wake_wr, &b, 1) < 0)
	;
#endif
}

    static void
ring_write(sup_sess_T *s, const char *buf, size_t n)
{
    size_t	tail = (s->head + s->len) % SUP_RING;
    size_t	first = SUP_RING - tail;

    if (first > n)
	first = n;
    memcpy(s->ring + tail, buf, first);
    if (n > first)
	memcpy(s->ring, buf + first, n - first);
    s->len += n;
}

    static void
ring_read(sup_sess_T *s, char *buf, size_t n)
{
    size_t	first = SUP_RING - s->head;

    if (first > n)
	first = n;
    memcpy(buf, s->ring + s->head, first);
    if (n > first)
	memcpy(buf + first, s->ring, n - first);
    s->head = (s->head + n) % SUP_RING;
    s->len -= n;
}

/*
 * Copy one drained chunk into the attached session's ring.  A hidden session
 * never calls this: its thread reads and drops, so it cannot block on the host.
 */
    static void
sup_enqueue(sup_sess_T *s, const char *buf, size_t n)
{
    size_t	off = 0;

    mu_lock(s);
    while (off < n && flag_get(&s->p.forward) && !flag_get(&s->p.stop))
    {
	size_t	chunk = n - off;

	while (s->len + chunk > SUP_RING && flag_get(&s->p.forward)
						&& !flag_get(&s->p.stop))
	    mu_wait(s);
	if (!flag_get(&s->p.forward) || flag_get(&s->p.stop))
	    break;
	if (chunk > SUP_RING - s->len)
	    chunk = SUP_RING - s->len;
	if (chunk == 0)
	    break;
	ring_write(s, buf + off, chunk);
	off += chunk;
	if (!s->wake_posted)
	{
	    s->wake_posted = 1;
	    sup_wake();
	}
    }
    mu_unlock(s);
}

    static sup_sess_T *
sup_find(int id)
{
    int		i;

    for (i = 0; i < SUP_MAX; ++i)
	if (sess[i].alive && sess[i].id == id)
	    return &sess[i];
    return NULL;
}

    static sup_sess_T *
sup_slot(void)
{
    int		i;

    for (i = 0; i < SUP_MAX; ++i)
	if (!sess[i].alive && !sess[i].thread_live && sess[i].id == 0)
	    return &sess[i];
    for (i = 0; i < SUP_MAX; ++i)
	if (!sess[i].alive && !sess[i].thread_live)
	    return &sess[i];
    return NULL;
}

    static int
any_alive(void)
{
    int		i;

    for (i = 0; i < SUP_MAX; ++i)
	if (sess[i].alive)
	    return 1;
    return 0;
}

    static int
next_id(void)
{
    int		i, m = 1;

    for (i = 0; i < SUP_MAX; ++i)
	if (sess[i].alive && sess[i].id > m)
	    m = sess[i].id;
    for (i = 0; i < stale_n; ++i)
	if (stale[i].pending && stale[i].id > m)
	    m = stale[i].id;
    for (i = 0; i < q_count; ++i)
    {
	int	k = (q_head + i) % SUP_MAX;

	if (jobq[k].kind == JOB_ADD && jobq[k].new_id > m)
	    m = jobq[k].new_id;
    }
    if (job_live && job.kind == JOB_ADD && job.new_id > m)
	m = job.new_id;
    return m + 1;
}

    static void
one_line(char *s)
{
    char	*p;

    for (p = s; *p != '\0'; ++p)
	if (*p == '\n' || *p == '\r' || *p == '\t')
	    *p = ' ';
}

    static int
fd_valid(sup_fd_T fd)
{
#ifdef _WIN32
    return fd != SUP_FD_NONE;
#else
    return fd >= 0;
#endif
}

    static void
fd_close(sup_fd_T fd)
{
    if (!fd_valid(fd))
	return;
#ifdef _WIN32
    closesocket(fd);
#else
    close(fd);
#endif
}

    static void
set_cloexec(sup_fd_T fd)
{
#ifndef _WIN32
    int		fl;

    if (fd < 0)
	return;
    fl = fcntl(fd, F_GETFD);
    if (fl >= 0)
	fcntl(fd, F_SETFD, fl | FD_CLOEXEC);
#else
    (void)fd;
#endif
}

    static void
set_nonblock(sup_fd_T fd)
{
#ifndef _WIN32
    int		fl;

    if (fd < 0)
	return;
    fl = fcntl(fd, F_GETFL);
    if (fl >= 0)
	fcntl(fd, F_SETFL, fl | O_NONBLOCK);
#else
    u_long	one = 1;

    ioctlsocket(fd, FIONBIO, &one);
#endif
}

    static void
sup_rand(void *buf, size_t n)
{
#ifdef _WIN32
    HCRYPTPROV	prov = 0;

    if (CryptAcquireContext(&prov, NULL, NULL, PROV_RSA_FULL,
						CRYPT_VERIFYCONTEXT | CRYPT_SILENT))
    {
	if (!CryptGenRandom(prov, (DWORD)n, (BYTE *)buf))
	    memset(buf, 0, n);
	CryptReleaseContext(prov, 0);
	return;
    }
    memset(buf, 0, n);
#else
    int		fd = open("/dev/urandom", O_RDONLY);
    size_t	got = 0;

    if (fd >= 0)
    {
	while (got < n)
	{
	    ssize_t	r = read(fd, (char *)buf + got, n - got);

	    if (r <= 0)
		break;
	    got += (size_t)r;
	}
	close(fd);
    }
    if (got < n)
	memset((char *)buf + got, 0, n - got);
#endif
}

    static void
make_token(void)
{
    unsigned char	raw[16];
    size_t		i;
    unsigned long	mix;

    sup_rand(raw, sizeof raw);
    mix = (unsigned long)time(NULL);
#ifdef _WIN32
    mix ^= (unsigned long)GetCurrentProcessId();
#else
    mix ^= (unsigned long)getpid();
#endif
    for (i = 0; i < sizeof raw; ++i)
	raw[i] ^= (unsigned char)(mix >> ((i % sizeof mix) * 8));
    for (i = 0; i < 16; ++i)
	sprintf(token + i * 2, "%02x", raw[i]);
    token[32] = '\0';
}

    static int
tok_eq(const char *got)
{
    size_t	i;
    unsigned	diff = 0;
    size_t	n = strlen(token);
    size_t	m = strlen(got);

    if (n != m)
	return 0;
    for (i = 0; i < n; ++i)
	diff |= (unsigned char)token[i] ^ (unsigned char)got[i];
    return diff == 0;
}

    static void
pick_accent(char *dst, size_t dstlen)
{
    int			used[8];
    int			i, j, free_n, choice;
    unsigned char	raw[4];
    unsigned		r;

    memset(used, 0, sizeof used);
    for (i = 0; i < SUP_MAX; ++i)
    {
	if (!sess[i].alive || sess[i].accent[0] == '\0')
	    continue;
	for (j = 0; sup_accents[j] != NULL; ++j)
	    if (strcmp(sess[i].accent, sup_accents[j]) == 0)
		used[j] = 1;
    }
    for (i = 0; i < q_count; ++i)
    {
	int	k = (q_head + i) % SUP_MAX;

	if (jobq[k].kind != JOB_ADD || jobq[k].accent[0] == '\0')
	    continue;
	for (j = 0; sup_accents[j] != NULL; ++j)
	    if (strcmp(jobq[k].accent, sup_accents[j]) == 0)
		used[j] = 1;
    }
    free_n = 0;
    for (j = 0; sup_accents[j] != NULL; ++j)
	if (!used[j])
	    ++free_n;
    if (free_n == 0)
    {
	free_n = 0;
	for (j = 0; sup_accents[j] != NULL; ++j)
	    ++free_n;
	memset(used, 0, sizeof used);
    }
    sup_rand(raw, sizeof raw);
    r = ((unsigned)raw[0] << 24) | ((unsigned)raw[1] << 16)
				| ((unsigned)raw[2] << 8) | raw[3];
    choice = (int)(r % (unsigned)free_n);
    for (j = 0; sup_accents[j] != NULL; ++j)
    {
	if (used[j])
	    continue;
	if (choice == 0)
	{
	    snprintf(dst, dstlen, "%s", sup_accents[j]);
	    return;
	}
	--choice;
    }
    snprintf(dst, dstlen, "%s", sup_accents[0]);
}

    static void
build_table(void)
{
    int		ids[SUP_MAX];
    int		n = 0;
    int		i, a, b;
    size_t	u = 0;

    if (table_buf == NULL)
	return;
    for (i = 0; i < SUP_MAX; ++i)
	if (sess[i].alive)
	    ids[n++] = sess[i].id;
    for (a = 1; a < n; ++a)
    {
	int	v = ids[a];

	b = a;
	while (b > 0 && ids[b - 1] > v)
	{
	    ids[b] = ids[b - 1];
	    --b;
	}
	ids[b] = v;
    }
    u += (size_t)snprintf(table_buf + u, SUP_TABLE - u, "TABLE\n");
    for (i = 0; i < n && u + 8 < SUP_TABLE; ++i)
    {
	sup_sess_T	*s = sup_find(ids[i]);
	const char	*accent;

	if (s == NULL)
	    continue;
	accent = s->accent[0] != '\0' ? s->accent : "-";
	u += (size_t)snprintf(table_buf + u, SUP_TABLE - u,
		"%d\t%s\t%s\t%d\t%s\n",
		s->id, s->name, accent, s->id == attached_id ? 1 : 0,
		s->worktree);
    }
    if (u + 5 < SUP_TABLE)
	snprintf(table_buf + u, SUP_TABLE - u, "END\n");
}

    static sup_link_T *
link_of(sup_sess_T *s)
{
    if (s == NULL || s->link < 0 || s->link >= SUP_LINK)
	return NULL;
    if (!links[s->link].used)
	return NULL;
    return &links[s->link];
}

    static void
link_close(sup_link_T *L)
{
    int		i;

    if (L == NULL || !L->used)
	return;
    fd_close(L->fd);
    L->fd = SUP_FD_NONE;
    free(L->out);
    L->out = NULL;
    L->used = 0;
    L->need_table = 0;
    L->need_stale = 0;
    L->err_len = 0;
    L->out_off = L->out_len = 0;
    L->in_len = 0;
    for (i = 0; i < SUP_MAX; ++i)
	if (sess[i].link >= 0 && &links[sess[i].link] == L)
	    sess[i].link = -1;
}

    static void
link_try_send(sup_link_T *L)
{
    if (L == NULL || !L->used || !fd_valid(L->fd) || L->out == NULL)
	return;
    while (L->out_off < L->out_len)
    {
#ifdef _WIN32
	int	n = send(L->fd, L->out + L->out_off,
				    (int)(L->out_len - L->out_off), 0);
#else
	ssize_t	n = send(L->fd, L->out + L->out_off,
				    L->out_len - L->out_off, MSG_NOSIGNAL);
#endif
	if (n < 0)
	{
#ifdef _WIN32
	    int	e = WSAGetLastError();

	    if (e == WSAEWOULDBLOCK)
		return;
#else
	    if (errno == EINTR)
		continue;
	    if (errno == EAGAIN || errno == EWOULDBLOCK)
		return;
#endif
	    link_close(L);
	    return;
	}
	if (n == 0)
	{
	    link_close(L);
	    return;
	}
	L->out_off += (size_t)n;
    }
    L->out_off = 0;
    L->out_len = 0;
    if (L->err_len > 0)
    {
	if (L->err_len >= SUP_TABLE)
	    L->err_len = SUP_TABLE - 1;
	memcpy(L->out, L->err, L->err_len);
	L->out_len = L->err_len;
	L->err_len = 0;
	link_try_send(L);
	return;
    }
    if (L->need_stale && stale_msg[0] != '\0')
    {
	size_t	n = strlen(stale_msg);

	if (n >= SUP_TABLE)
	    n = SUP_TABLE - 1;
	memcpy(L->out, stale_msg, n);
	L->out_len = n;
	L->need_stale = 0;
	link_try_send(L);
	return;
    }
    if (L->need_table && table_buf != NULL)
    {
	size_t	n = strlen(table_buf);

	if (n >= SUP_TABLE)
	    n = SUP_TABLE - 1;
	memcpy(L->out, table_buf, n);
	L->out_len = n;
	L->need_table = 0;
	link_try_send(L);
    }
}

    static void
link_want_stale(sup_link_T *L)
{
    if (L == NULL || !L->used || L->out == NULL || stale_msg[0] == '\0')
	return;
    L->need_stale = 1;
    if (L->out_len == 0 && L->err_len == 0)
	link_try_send(L);
}

    static void
link_want_table(sup_link_T *L)
{
    if (L == NULL || !L->used || L->out == NULL)
	return;
    if (L->out_len == 0)
    {
	L->need_table = 1;
	link_try_send(L);
    }
    else
	L->need_table = 1;
}

    static void
link_want_err(sup_link_T *L, const char *msg)
{
    char	line[480];
    size_t	n;

    if (L == NULL || !L->used)
	return;
    snprintf(line, sizeof line, "ERR %s\n", msg);
    n = strlen(line);
    if (L->err_len + n >= sizeof L->err)
	return;
    memcpy(L->err + L->err_len, line, n);
    L->err_len += n;
    if (L->out_len == 0)
	link_try_send(L);
}

    static void
sup_broadcast(void)
{
    int		i;

    build_table();
    for (i = 0; i < SUP_LINK; ++i)
	if (links[i].used && links[i].idx >= 0)
	    link_want_table(&links[i]);
}

    static void
err_to(int id, const char *msg)
{
    sup_sess_T	*s = sup_find(id);

    if (s == NULL)
	s = sup_find(attached_id);
    if (s != NULL)
	link_want_err(link_of(s), msg);
}

/* --- git and worktrees -------------------------------------------------- */

    static int
find_git(void)
{
    if (git_exe[0] != '\0')
	return 1;
#ifdef _WIN32
    if (SearchPathA(NULL, "git.exe", NULL, sizeof git_exe, git_exe, NULL) > 0
	    || SearchPathA(NULL, "git", NULL, sizeof git_exe, git_exe, NULL) > 0)
	return 1;
    git_exe[0] = '\0';
    return 0;
#else
    const char	*path = getenv("PATH");
    const char	*p;
    char	buf[SUP_PATH];

    if (path == NULL || path[0] == '\0')
	path = "/usr/bin:/bin";
    p = path;
    while (*p != '\0')
    {
	const char	*colon = strchr(p, ':');
	size_t		n = colon != NULL ? (size_t)(colon - p) : strlen(p);

	if (n > 0 && n + 5 < sizeof buf)
	{
	    memcpy(buf, p, n);
	    memcpy(buf + n, "/git", 5);
	    if (access(buf, X_OK) == 0)
	    {
		snprintf(git_exe, sizeof git_exe, "%s", buf);
		return 1;
	    }
	}
	if (colon == NULL)
	    break;
	p = colon + 1;
    }
    return 0;
#endif
}

#ifndef _WIN32
    static void
child_closefds(void)
{
    int		fd;
    int		lim = 1024;

    for (fd = 3; fd < lim; ++fd)
	close(fd);
}

/*
 * Forked while other threads exist.  Only async-signal-safe calls run here,
 * then execv.  argv and envp were built by the parent before the fork.
 */
    static void
exec_child(const char *cwd, int stdin_fd, int stdout_fd, int stderr_fd,
	const char *file, char *const argv[], char *const envp[])
{
    sigset_t	set;

    sigemptyset(&set);
    sigprocmask(SIG_SETMASK, &set, NULL);
    if (cwd != NULL && cwd[0] != '\0' && chdir(cwd) != 0)
	_exit(127);
    if (stdin_fd >= 0)
	(void)dup2(stdin_fd, 0);
    if (stdout_fd >= 0)
	(void)dup2(stdout_fd, 1);
    if (stderr_fd >= 0)
	(void)dup2(stderr_fd, 2);
    child_closefds();
    execve(file, argv, envp);
    _exit(127);
}

    static int
run_capture(char *const argv[], const char *cwd, char *err, size_t errlen)
{
    int		outp[2], errp[2], devnull, st = 0;
    pid_t	pid;
    char	sink[512];

    if (pipe(outp) < 0 || pipe(errp) < 0)
	return -1;
    devnull = open("/dev/null", O_RDONLY);
    pid = fork();
    if (pid < 0)
    {
	close(outp[0]); close(outp[1]);
	close(errp[0]); close(errp[1]);
	if (devnull >= 0)
	    close(devnull);
	return -1;
    }
    if (pid == 0)
	exec_child(cwd, devnull, outp[1], errp[1], argv[0], argv, environ);
    if (devnull >= 0)
	close(devnull);
    close(outp[1]);
    close(errp[1]);
    if (err != NULL && errlen > 0)
	err[0] = '\0';
    for (;;)
    {
	ssize_t	n = read(errp[0], sink, sizeof sink);

	if (n < 0)
	{
	    if (errno == EINTR)
		continue;
	    break;
	}
	if (n == 0)
	    break;
	if (err != NULL && errlen > 1)
	{
	    size_t	have = strlen(err);

	    if (have + 1 < errlen)
	    {
		size_t	take = (size_t)n;

		if (take > errlen - have - 1)
		    take = errlen - have - 1;
		memcpy(err + have, sink, take);
		err[have + take] = '\0';
	    }
	}
    }
    while (read(outp[0], sink, sizeof sink) > 0)
	;
    close(outp[0]);
    close(errp[0]);
    while (waitpid(pid, &st, 0) < 0)
    {
	if (errno != EINTR)
	    return -1;
    }
    if (WIFEXITED(st))
	return WEXITSTATUS(st);
    return -1;
}
#else
    static int
run_capture(char *const argv[], const char *cwd, char *err, size_t errlen)
{
    SECURITY_ATTRIBUTES sa;
    HANDLE		out_r = NULL, out_w = NULL, err_r = NULL, err_w = NULL;
    STARTUPINFOA	si;
    PROCESS_INFORMATION pi;
    char		cmd[SUP_PATH * 2];
    size_t		u = 0;
    int			i, code = -1;
    DWORD		got;

    memset(&sa, 0, sizeof sa);
    sa.nLength = sizeof sa;
    sa.bInheritHandle = TRUE;
    if (!CreatePipe(&out_r, &out_w, &sa, 0) || !CreatePipe(&err_r, &err_w, &sa, 0))
	return -1;
    SetHandleInformation(out_r, HANDLE_FLAG_INHERIT, 0);
    SetHandleInformation(err_r, HANDLE_FLAG_INHERIT, 0);
    cmd[0] = '\0';
    for (i = 0; argv[i] != NULL && u + 3 < sizeof cmd; ++i)
    {
	const char	*a = argv[i];
	int		quote = strchr(a, ' ') != NULL || a[0] == '\0';

	if (u > 0 && u + 1 < sizeof cmd)
	    cmd[u++] = ' ';
	if (quote && u + 1 < sizeof cmd)
	    cmd[u++] = '"';
	while (*a != '\0' && u + 2 < sizeof cmd)
	{
	    if (*a == '"')
		cmd[u++] = '\\';
	    cmd[u++] = *a++;
	}
	if (quote && u + 1 < sizeof cmd)
	    cmd[u++] = '"';
	cmd[u] = '\0';
    }
    memset(&si, 0, sizeof si);
    si.cb = sizeof si;
    si.dwFlags = STARTF_USESTDHANDLES;
    si.hStdInput = GetStdHandle(STD_INPUT_HANDLE);
    si.hStdOutput = out_w;
    si.hStdError = err_w;
    memset(&pi, 0, sizeof pi);
    if (!CreateProcessA(NULL, cmd, NULL, NULL, TRUE, CREATE_NO_WINDOW,
			NULL, cwd, &si, &pi))
    {
	CloseHandle(out_r); CloseHandle(out_w);
	CloseHandle(err_r); CloseHandle(err_w);
	return -1;
    }
    CloseHandle(out_w);
    CloseHandle(err_w);
    if (err != NULL && errlen > 0)
	err[0] = '\0';
    for (;;)
    {
	char	sink[512];

	if (!ReadFile(err_r, sink, sizeof sink, &got, NULL) || got == 0)
	    break;
	if (err != NULL && errlen > 1)
	{
	    size_t	have = strlen(err);

	    if (have + 1 < errlen)
	    {
		size_t	take = got;

		if (take > errlen - have - 1)
		    take = errlen - have - 1;
		memcpy(err + have, sink, take);
		err[have + take] = '\0';
	    }
	}
    }
    CloseHandle(err_r);
    while (ReadFile(out_r, cmd, 256, &got, NULL) && got > 0)
	;
    CloseHandle(out_r);
    WaitForSingleObject(pi.hProcess, INFINITE);
    if (GetExitCodeProcess(pi.hProcess, &got))
	code = (int)got;
    CloseHandle(pi.hThread);
    CloseHandle(pi.hProcess);
    return code;
}
#endif

    static void
dirname_of(const char *path, char *out, size_t n)
{
    const char	*slash;

    snprintf(out, n, "%s", path);
    slash = strrchr(out, '/');
#ifdef _WIN32
    {
	const char	*b = strrchr(out, '\\');

	if (b != NULL && (slash == NULL || b > slash))
	    slash = b;
    }
#endif
    if (slash == NULL)
	return;
    if (slash == out)
	out[1] = '\0';
    else
	*(char *)slash = '\0';
}

    static void
basename_of(const char *path, char *out, size_t n)
{
    const char	*slash = strrchr(path, '/');
#ifdef _WIN32
    const char	*b = strrchr(path, '\\');

    if (b != NULL && (slash == NULL || b > slash))
	slash = b;
#endif
    snprintf(out, n, "%s", slash != NULL ? slash + 1 : path);
}

    static int
resolve_main(const char *cwd, char *out, size_t outlen, char *err, size_t errlen)
{
    char	*argv[6];
    char	buf[SUP_PATH];
    char	combined[SUP_PATH];
    if (!find_git())
    {
	snprintf(err, errlen, "aVim: git was not found");
	return -1;
    }
    argv[0] = git_exe;
    argv[1] = "-C";
    argv[2] = (char *)cwd;
    argv[3] = "rev-parse";
    argv[4] = "--git-common-dir";
    argv[5] = NULL;
    /* run_capture keeps stderr.  stdout is drained.  Ask git to print into
     * the error buffer by swapping: --git-common-dir is one line on stdout.
     * Spawn with stdout and stderr joined by a second argv style: use
     * "git rev-parse" and read a file.  A pipe is in run_capture; extend it
     * by running and parsing stderr empty.  Fall through to a local reader. */
    {
#ifndef _WIN32
	int	p[2];
	pid_t	pid;
	size_t	got = 0;
	int	st = 0;

	if (pipe(p) < 0)
	    return -1;
	pid = fork();
	if (pid < 0)
	{
	    close(p[0]);
	    close(p[1]);
	    return -1;
	}
	if (pid == 0)
	{
	    int	devnull = open("/dev/null", O_RDONLY);

	    exec_child(cwd, devnull, p[1], devnull, git_exe, argv, environ);
	}
	close(p[1]);
	while (got + 1 < sizeof buf)
	{
	    ssize_t	r = read(p[0], buf + got, sizeof buf - 1 - got);

	    if (r < 0)
	    {
		if (errno == EINTR)
		    continue;
		break;
	    }
	    if (r == 0)
		break;
	    got += (size_t)r;
	}
	buf[got] = '\0';
	close(p[0]);
	while (waitpid(pid, &st, 0) < 0 && errno == EINTR)
	    ;
	if (!WIFEXITED(st) || WEXITSTATUS(st) != 0)
	{
	    snprintf(err, errlen, "aVim: not a git repository");
	    return -1;
	}
#else
	/* Windows: git -C cwd rev-parse writes the path.  Reuse run_capture
	 * by pointing --git-common-dir at a message we can see on stderr with
	 * a wrapper.  Call git and read the pipe inside run_capture is not
	 * available, so run CreateProcess here is already in run_capture.
	 * Duplicate the stdout read by invoking run_capture is insufficient.
	 * Use _popen which is fine on the worker thread (it is the only
	 * thread that calls it, and it does not fork). */
	char	cmd[SUP_PATH + 128];
	FILE	*pp;
	int	code;

	snprintf(cmd, sizeof cmd, "\"%s\" -C \"%s\" rev-parse --git-common-dir",
		git_exe, cwd);
	pp = _popen(cmd, "r");
	if (pp == NULL)
	{
	    snprintf(err, errlen, "aVim: not a git repository");
	    return -1;
	}
	if (fgets(buf, sizeof buf, pp) == NULL)
	    buf[0] = '\0';
	code = _pclose(pp);
	if (code != 0 || buf[0] == '\0')
	{
	    snprintf(err, errlen, "aVim: not a git repository");
	    return -1;
	}
#endif
    }
    {
	char	*nl = strchr(buf, '\n');

	if (nl != NULL)
	    *nl = '\0';
	nl = strchr(buf, '\r');
	if (nl != NULL)
	    *nl = '\0';
    }
    if (buf[0] == '\0')
    {
	snprintf(err, errlen, "aVim: not a git repository");
	return -1;
    }
    if (buf[0] != '/' && !(isalpha((unsigned char)buf[0]) && buf[1] == ':'))
    {
	snprintf(combined, sizeof combined, "%s/%s", cwd, buf);
	snprintf(buf, sizeof buf, "%s", combined);
    }
    dirname_of(buf, out, outlen);
    return 0;
}

    static void
job_add(sup_job_T *j)
{
    char	*argv[12];
    char	parent[SUP_PATH];
    char	base[256];
    char	dir[SUP_PATH];
    char	err[512];
    int		code;

    j->ok = 0;
    j->err[0] = '\0';
    if (resolve_main(j->cwd, j->main_root, sizeof j->main_root, err, sizeof err) != 0)
    {
	snprintf(j->err, sizeof j->err, "%s", err[0] != '\0' ? err
						: "aVim: not a git repository");
	return;
    }
    dirname_of(j->main_root, parent, sizeof parent);
    basename_of(j->main_root, base, sizeof base);
    snprintf(dir, sizeof dir, "%s/%s.sessions", parent, base);
    snprintf(j->path, sizeof j->path, "%s/session-%d", dir, j->new_id);
    snprintf(j->branch, sizeof j->branch, "avim/session-%d", j->new_id);
#ifdef _WIN32
    if (GetFileAttributesA(j->path) != INVALID_FILE_ATTRIBUTES)
#else
    if (access(j->path, F_OK) == 0)
#endif
    {
	snprintf(j->err, sizeof j->err,
		"aVim: path already exists: %s", j->path);
	return;
    }
    argv[0] = git_exe;
    argv[1] = "-C";
    argv[2] = j->cwd;
    argv[3] = "show-ref";
    argv[4] = "--verify";
    argv[5] = "--quiet";
    argv[6] = malloc(128);
    if (argv[6] == NULL)
    {
	snprintf(j->err, sizeof j->err, "aVim: out of memory");
	return;
    }
    snprintf(argv[6], 128, "refs/heads/%s", j->branch);
    argv[7] = NULL;
    code = run_capture(argv, j->cwd, err, sizeof err);
    free(argv[6]);
    if (code == 0)
    {
	snprintf(j->err, sizeof j->err,
		"aVim: branch already exists: %s at %s", j->branch, j->path);
	return;
    }
#ifdef _WIN32
    CreateDirectoryA(dir, NULL);
#else
    mkdir(dir, 0755);
#endif
    argv[0] = git_exe;
    argv[1] = "-C";
    argv[2] = j->cwd;
    argv[3] = "worktree";
    argv[4] = "add";
    argv[5] = "-b";
    argv[6] = j->branch;
    argv[7] = j->path;
    argv[8] = "HEAD";
    argv[9] = NULL;
    err[0] = '\0';
    code = run_capture(argv, j->cwd, err, sizeof err);
    if (code != 0)
    {
	one_line(err);
	if (err[0] == '\0')
	    snprintf(j->err, sizeof j->err,
		    "aVim: could not create %s", j->path);
	else
	    snprintf(j->err, sizeof j->err, "aVim: %s", err);
	return;
    }
    j->ok = 1;
}

    static void
job_remove(sup_job_T *j)
{
    char	*argv[10];
    char	err[512];
    char	dir[SUP_PATH];
    const char	*cwd;

    int		exists;
    char	owner[SUP_PATH];

    j->ok = 0;
    cwd = main_root[0] != '\0' ? main_root : j->cwd;
    if (!find_git())
    {
	snprintf(j->err, sizeof j->err, "aVim: git was not found");
	return;
    }
#ifdef _WIN32
    exists = GetFileAttributesA(j->path) != INVALID_FILE_ATTRIBUTES;
#else
    exists = access(j->path, F_OK) == 0;
#endif
    argv[0] = git_exe;
    argv[1] = "-C";
    argv[2] = (char *)cwd;
    argv[3] = "worktree";
    argv[4] = "remove";
    argv[5] = "--force";
    argv[6] = j->path;
    argv[7] = NULL;
    err[0] = '\0';
    if (exists && run_capture(argv, cwd, err, sizeof err) != 0)
    {
	one_line(err);
	snprintf(j->err, sizeof j->err, "aVim: could not remove %s%s%s",
		j->path, err[0] != '\0' ? ": " : "", err);
	return;
    }
    argv[3] = "branch";
    argv[4] = "-D";
    argv[5] = j->branch;
    argv[6] = NULL;
    (void)run_capture(argv, cwd, err, sizeof err);
    snprintf(owner, sizeof owner, "%s.owner", j->path);
    remove(owner);
    dirname_of(j->path, dir, sizeof dir);
#ifdef _WIN32
    RemoveDirectoryA(dir);
#else
    rmdir(dir);
#endif
    j->ok = 1;
    j->err[0] = '\0';
}

/* Attach a worktree that already has a branch.  The files in that directory
 * are the session's diffs; this does not create a new branch. */
    static void
job_adopt(sup_job_T *j)
{
    char	*argv[10];
    char	err[512];
    char	dir[SUP_PATH];
    const char	*cwd;
    int		exists;

    j->ok = 0;
    cwd = main_root[0] != '\0' ? main_root : j->cwd;
    if (!find_git())
    {
	snprintf(j->err, sizeof j->err, "aVim: git was not found");
	return;
    }
#ifdef _WIN32
    exists = GetFileAttributesA(j->path) != INVALID_FILE_ATTRIBUTES;
#else
    exists = access(j->path, F_OK) == 0;
#endif
    if (exists)
    {
	j->ok = 1;
	return;
    }
    dirname_of(j->path, dir, sizeof dir);
#ifdef _WIN32
    CreateDirectoryA(dir, NULL);
#else
    mkdir(dir, 0755);
#endif
    argv[0] = git_exe;
    argv[1] = "-C";
    argv[2] = (char *)cwd;
    argv[3] = "worktree";
    argv[4] = "add";
    argv[5] = j->path;
    argv[6] = j->branch;
    argv[7] = NULL;
    err[0] = '\0';
    if (run_capture(argv, cwd, err, sizeof err) != 0)
    {
	one_line(err);
	if (err[0] == '\0')
	    snprintf(j->err, sizeof j->err, "aVim: could not restore %s", j->path);
	else
	    snprintf(j->err, sizeof j->err, "aVim: %s", err);
	return;
    }
    j->ok = 1;
}

#ifdef _WIN32
    static unsigned __stdcall
job_thread_fn(void *unused)
#else
    static void *
job_thread_fn(void *unused)
#endif
{
    (void)unused;
    if (job.kind == JOB_ADD)
	job_add(&job);
    else if (job.kind == JOB_ADOPT)
	job_adopt(&job);
    else if (job.kind == JOB_REMOVE)
	job_remove(&job);
#ifdef _WIN32
    SetEvent(wake_event);
    return 0;
#else
    {
	char	b = 'j';

	if (job_wr >= 0 && write(job_wr, &b, 1) < 0)
	    ;
    }
    return NULL;
#endif
}

    static void
sup_pump_job(void)
{
    if (job_live || q_count == 0)
	return;
    job = jobq[q_head];
    q_head = (q_head + 1) % SUP_MAX;
    --q_count;
    job_live = 1;
    job_threaded = 0;
#ifdef _WIN32
    job_thread = (HANDLE)_beginthreadex(NULL, 0, job_thread_fn, NULL, 0, NULL);
    if (job_thread == NULL)
    {
	if (job.kind == JOB_ADD)
	    job_add(&job);
	else if (job.kind == JOB_ADOPT)
	    job_adopt(&job);
	else if (job.kind == JOB_REMOVE)
	    job_remove(&job);
	if (wake_event != NULL)
	    SetEvent(wake_event);
    }
    else
	job_threaded = 1;
#else
    if (pthread_create(&job_thread, NULL, job_thread_fn, NULL) != 0)
    {
	char	b = 'j';

	if (job.kind == JOB_ADD)
	    job_add(&job);
	else if (job.kind == JOB_ADOPT)
	    job_adopt(&job);
	else if (job.kind == JOB_REMOVE)
	    job_remove(&job);
	if (job_wr >= 0 && write(job_wr, &b, 1) < 0)
	    ;
    }
    else
	job_threaded = 1;
#endif
}

    static void
enqueue_job(sup_job_T *j)
{
    if (q_count >= SUP_MAX)
    {
	err_to(j->req_id, "aVim: too many session operations");
	return;
    }
    jobq[q_tail] = *j;
    q_tail = (q_tail + 1) % SUP_MAX;
    ++q_count;
    sup_pump_job();
}

    static void
finish_job(void)
{
    sup_job_T	done;

#ifdef _WIN32
    if (job_threaded && job_thread != NULL)
    {
	WaitForSingleObject(job_thread, INFINITE);
	CloseHandle(job_thread);
	job_thread = NULL;
    }
#else
    if (job_live && job_threaded)
	pthread_join(job_thread, NULL);
#endif
    done = job;
    job_live = 0;
    if (done.kind == JOB_ADD || done.kind == JOB_ADOPT)
    {
	if (!done.ok)
	    err_to(done.req_id, done.err[0] != '\0' ? done.err
		    : done.kind == JOB_ADOPT
		    ? "aVim: could not restore the session"
		    : "aVim: could not create the session");
	else
	{
	    sup_sess_T	*s;

	    if (main_root[0] == '\0')
		snprintf(main_root, sizeof main_root, "%s", done.main_root);
	    s = sup_slot();
	    if (s == NULL)
		err_to(done.req_id, "aVim: too many sessions");
	    else
	    {
		memset(s, 0, sizeof *s);
		s->id = done.new_id;
		s->link = -1;
#ifdef _WIN32
		s->p.in_write = NULL;
		s->p.out_read = NULL;
		s->p.proc = NULL;
		s->p.job = NULL;
		s->p.conpty = NULL;
#else
		s->p.master = -1;
		s->p.pid = -1;
#endif
		snprintf(s->name, sizeof s->name, "Session %d", done.new_id);
		snprintf(s->accent, sizeof s->accent, "%s", done.accent);
		snprintf(s->worktree, sizeof s->worktree, "%s", done.path);
		snprintf(s->branch, sizeof s->branch, "%s", done.branch);
		if (!sup_spawn(s))
		{
		    sup_job_T	rm;

		    err_to(done.req_id, "aVim: could not start the session");
		    memset(&rm, 0, sizeof rm);
		    rm.kind = JOB_REMOVE;
		    rm.req_id = done.req_id;
		    rm.new_id = done.new_id;
		    snprintf(rm.path, sizeof rm.path, "%s", done.path);
		    snprintf(rm.branch, sizeof rm.branch, "%s", done.branch);
		    snprintf(rm.cwd, sizeof rm.cwd, "%s", done.cwd);
		    enqueue_job(&rm);
		    s->id = 0;
		}
		else
		{
		    write_owner(s->worktree);
		    if (done.kind == JOB_ADD)
			sup_attach(s->id, 1);
		    else
			sup_broadcast();
		}
	    }
	}
    }
    else if (done.kind == JOB_REMOVE)
    {
	if (done.ok)
	    stale_drop(done.new_id);
	else if (done.err[0] != '\0')
	    err_to(attached_id, done.err);
    }
    sup_pump_job();
}

    static void
drain_jobs(void)
{
    int		n = 0;

    while ((job_live || q_count > 0) && n < SUP_MAX * 2)
    {
	++n;
	if (!job_live)
	    sup_pump_job();
	if (job_live)
	    finish_job();
    }
}

/* --- pty, threads, spawn ------------------------------------------------ */

#ifndef _WIN32
    static void
sup_usr1(int sig)
{
    int		saved = errno;

    (void)sig;
    errno = saved;
}

    static void
sup_signal(int sig)
{
    char	b;
    int		saved = errno;

    if (sig == SIGCHLD)
	b = 'c';
    else if (sig == SIGWINCH)
	b = 'w';
    else if (sig == SIGHUP)
	b = 'h';
    else
	b = 't';
    if (sig_wr >= 0 && write(sig_wr, &b, 1) < 0)
	;
    errno = saved;
}

    static void
sup_signals(void)
{
    struct sigaction	sa;

    memset(&sa, 0, sizeof sa);
    sa.sa_handler = sup_signal;
    sigemptyset(&sa.sa_mask);
    sigaction(SIGCHLD, &sa, NULL);
    sigaction(SIGWINCH, &sa, NULL);
    sigaction(SIGTERM, &sa, NULL);
    sigaction(SIGHUP, &sa, NULL);
    sigaction(SIGINT, &sa, NULL);
    sigaction(SIGQUIT, &sa, NULL);
    sa.sa_handler = sup_usr1;
    sigaction(SIGUSR1, &sa, NULL);
    signal(SIGPIPE, SIG_IGN);
}

    static int
sup_openpty(int *master, int *slave)
{
    int			m, s;
    char		*name;
    struct sigaction	old, dfl;
    struct winsize	ws;

    m = posix_openpt(O_RDWR | O_NOCTTY);
    if (m < 0)
	return -1;
    set_cloexec(m);
    memset(&dfl, 0, sizeof dfl);
    dfl.sa_handler = SIG_DFL;
    sigemptyset(&dfl.sa_mask);
    sigaction(SIGCHLD, &dfl, &old);
    if (grantpt(m) != 0 || unlockpt(m) != 0)
    {
	sigaction(SIGCHLD, &old, NULL);
	close(m);
	return -1;
    }
    sigaction(SIGCHLD, &old, NULL);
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
    set_cloexec(s);
    ws.ws_row = (unsigned short)host_rows;
    ws.ws_col = (unsigned short)host_cols;
    ws.ws_xpixel = 0;
    ws.ws_ypixel = 0;
    ioctl(m, TIOCSWINSZ, &ws);
    set_nonblock(m);
    *master = m;
    *slave = s;
    return 0;
}

    static void *
reader_fn(void *arg)
{
    sup_sess_T	*s = arg;
    char	buf[SUP_READ];
    sigset_t	set;

    /* The main thread owns SIGCHLD and SIGWINCH.  This thread only drains. */
    sigemptyset(&set);
    sigaddset(&set, SIGCHLD);
    sigaddset(&set, SIGWINCH);
    sigaddset(&set, SIGTERM);
    sigaddset(&set, SIGHUP);
    sigaddset(&set, SIGINT);
    pthread_sigmask(SIG_BLOCK, &set, NULL);
    for (;;)
    {
	struct pollfd	pfd;
	int		pr;
	ssize_t		n;

	if (flag_get(&s->p.stop))
	    break;
	pfd.fd = s->p.master;
	pfd.events = POLLIN;
	pfd.revents = 0;
	pr = poll(&pfd, 1, -1);
	if (pr < 0)
	{
	    if (errno == EINTR)
		continue;
	    break;
	}
	n = read(s->p.master, buf, sizeof buf);
	if (n < 0)
	{
	    if (errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK)
		continue;
	    break;
	}
	if (n == 0)
	    break;
	if (!flag_get(&s->p.forward))
	    continue;
	sup_enqueue(s, buf, (size_t)n);
    }
    flag_set(&s->p.eof_flag, 1);
    sup_wake();
    return NULL;
}

    static char **
build_child_argv(void)
{
    int		i, extra = 1;
    char	**a;

    for (i = 0; i < g_argc; ++i)
	if (strcmp(g_argv[i], "--avim-session") == 0)
	    extra = 0;
    a = malloc((size_t)(g_argc + extra + 1) * sizeof(char *));
    if (a == NULL)
	return NULL;
    for (i = 0; i < g_argc; ++i)
	a[i] = g_argv[i];
    if (extra)
	a[g_argc] = "--avim-session";
    a[g_argc + extra] = NULL;
    return a;
}

    static char **
build_child_env(sup_sess_T *s)
{
    extern char	**environ;
    int		n = 0, i, j;
    char	**e;
    char	*id, *name, *accent, *port, *tok;

    while (environ[n] != NULL)
	++n;
    e = malloc((size_t)(n + 6) * sizeof(char *));
    id = malloc(64);
    name = malloc(64);
    accent = malloc(64);
    port = malloc(64);
    tok = malloc(80);
    if (e == NULL || id == NULL || name == NULL || accent == NULL
	    || port == NULL || tok == NULL)
    {
	free(e); free(id); free(name); free(accent); free(port); free(tok);
	return NULL;
    }
    snprintf(id, 64, "AVIM_SESSION_ID=%d", s->id);
    snprintf(name, 64, "AVIM_SESSION_NAME=%s", s->name);
    snprintf(accent, 64, "AVIM_SESSION_ACCENT=%s", s->accent);
    snprintf(port, 64, "AVIM_SESSION_PORT=%d", sup_port);
    snprintf(tok, 80, "AVIM_SESSION_TOKEN=%s", token);
    j = 0;
    for (i = 0; i < n; ++i)
    {
	if (strncmp(environ[i], "AVIM_SESSION_", 13) == 0)
	    continue;
	e[j++] = environ[i];
    }
    e[j++] = id;
    e[j++] = name;
    e[j++] = accent;
    e[j++] = port;
    e[j++] = tok;
    e[j] = NULL;
    return e;
}

    static void
free_child_env(char **e)
{
    int		i;

    if (e == NULL)
	return;
    for (i = 0; e[i] != NULL; ++i)
	if (strncmp(e[i], "AVIM_SESSION_", 13) == 0)
	    free(e[i]);
    free(e);
}

    static int
self_exe(const char *argv0)
{
#ifdef __linux__
    ssize_t	n = readlink("/proc/self/exe", exe_path, sizeof exe_path - 1);

    if (n > 0)
    {
	exe_path[n] = '\0';
	return 1;
    }
#endif
#ifdef __APPLE__
    {
	uint32_t	sz = sizeof exe_path;

	if (_NSGetExecutablePath(exe_path, &sz) == 0)
	    return 1;
    }
#endif
    if (argv0 != NULL && strchr(argv0, '/') != NULL)
    {
	char	*rp = realpath(argv0, exe_path);

	if (rp != NULL)
	    return 1;
    }
    if (argv0 != NULL)
    {
	const char	*path = getenv("PATH");
	const char	*p;

	if (path == NULL)
	    path = "/usr/bin:/bin";
	p = path;
	while (*p != '\0')
	{
	    const char	*colon = strchr(p, ':');
	    size_t	n = colon != NULL ? (size_t)(colon - p) : strlen(p);
	    char	buf[SUP_PATH];

	    if (n + 1 + strlen(argv0) + 1 < sizeof buf)
	    {
		memcpy(buf, p, n);
		buf[n] = '/';
		memcpy(buf + n + 1, argv0, strlen(argv0) + 1);
		if (access(buf, X_OK) == 0)
		{
		    snprintf(exe_path, sizeof exe_path, "%s", buf);
		    return 1;
		}
	    }
	    if (colon == NULL)
		break;
	    p = colon + 1;
	}
    }
    return 0;
}

    static int
sup_spawn(sup_sess_T *s)
{
    int		master = -1, slave = -1;
    char	**argv, **envp;
    pid_t	pid;

    s->ring = malloc(SUP_RING);
    if (s->ring == NULL)
	return 0;
    if (sup_openpty(&master, &slave) != 0)
    {
	free(s->ring);
	s->ring = NULL;
	return 0;
    }
    argv = build_child_argv();
    envp = build_child_env(s);
    if (argv == NULL || envp == NULL)
    {
	free(argv);
	free_child_env(envp);
	close(master);
	close(slave);
	free(s->ring);
	s->ring = NULL;
	return 0;
    }
    mu_init(s);
    flag_set(&s->p.forward, s->id == attached_id);
    flag_set(&s->p.stop, 0);
    flag_set(&s->p.eof_flag, 0);
    s->p.master = master;
    pid = fork();
    if (pid < 0)
    {
	free(argv);
	free_child_env(envp);
	close(master);
	close(slave);
	free(s->ring);
	s->ring = NULL;
	return 0;
    }
    if (pid == 0)
    {
	(void)setsid();
	(void)ioctl(slave, TIOCSCTTY, 0);
	exec_child(s->worktree, slave, slave, slave, exe_path, argv, envp);
    }
    free(argv);
    free_child_env(envp);
    close(slave);
    s->p.pid = pid;
    s->alive = 1;
    if (pthread_create(&s->p.thread, NULL, reader_fn, s) != 0)
    {
	kill_pid(pid, SIGKILL);
	waitpid(pid, NULL, 0);
	close(master);
	free(s->ring);
	s->ring = NULL;
	s->alive = 0;
	s->p.master = -1;
	return 0;
    }
    s->thread_live = 1;
    return 1;
}

    static void
stop_reader(sup_sess_T *s)
{
    if (!s->thread_live)
    {
	if (s->p.master >= 0)
	{
	    close(s->p.master);
	    s->p.master = -1;
	}
	return;
    }
    flag_set(&s->p.stop, 1);
    flag_set(&s->p.forward, 0);
    mu_lock(s);
    mu_broadcast(s);
    mu_unlock(s);
    if (!flag_get(&s->p.eof_flag))
	pthread_kill(s->p.thread, SIGUSR1);
    pthread_join(s->p.thread, NULL);
    s->thread_live = 0;
    if (s->p.master >= 0)
    {
	close(s->p.master);
	s->p.master = -1;
    }
}

    static void
resize_all(void)
{
    int			i;
    struct winsize	ws;

    if (ioctl(STDIN_FILENO, TIOCGWINSZ, &ws) == 0
	    && ws.ws_row > 0 && ws.ws_col > 0)
    {
	host_rows = ws.ws_row;
	host_cols = ws.ws_col;
    }
    for (i = 0; i < SUP_MAX; ++i)
    {
	if (!sess[i].alive || sess[i].p.master < 0)
	    continue;
	ws.ws_row = (unsigned short)host_rows;
	ws.ws_col = (unsigned short)host_cols;
	ws.ws_xpixel = 0;
	ws.ws_ypixel = 0;
	ioctl(sess[i].p.master, TIOCSWINSZ, &ws);
	if (sess[i].p.pid > 0)
	    kill(sess[i].p.pid, SIGWINCH);
    }
}

    static void
redraw_one(sup_sess_T *s)
{
    struct winsize	ws;

    if (s == NULL || s->p.master < 0)
	return;
    ws.ws_row = (unsigned short)host_rows;
    ws.ws_col = (unsigned short)host_cols;
    ws.ws_xpixel = 0;
    ws.ws_ypixel = 0;
    ioctl(s->p.master, TIOCSWINSZ, &ws);
    if (s->p.pid > 0)
	kill(s->p.pid, SIGWINCH);
}

    static void
raw_enter(void)
{
    struct termios	raw;

    static const char	enter_alt[] = "\033[?1049h";

    if (tcgetattr(STDIN_FILENO, &raw_orig) != 0)
	return;
    raw = raw_orig;
    cfmakeraw(&raw);
    tcsetattr(STDIN_FILENO, TCSANOW, &raw);
    fl_in = fcntl(STDIN_FILENO, F_GETFL);
    fl_out = fcntl(STDOUT_FILENO, F_GETFL);
    /* Still blocking, so the enter sequence is written whole. */
    host_write_all(enter_alt, sizeof enter_alt - 1);
    if (fl_in >= 0)
	fcntl(STDIN_FILENO, F_SETFL, fl_in | O_NONBLOCK);
    if (fl_out >= 0)
	fcntl(STDOUT_FILENO, F_SETFL, fl_out | O_NONBLOCK);
    raw_on = 1;
}

    static void
raw_leave(void)
{
    static const char	leave_alt[] = "\033[?1049l\033[?25h\033[0m";

    if (!raw_on)
	return;
    alt_len = 0;
    out_off = 0;
    out_len = 0;
    if (fl_out >= 0)
	fcntl(STDOUT_FILENO, F_SETFL, fl_out);
    host_write_all(leave_alt, sizeof leave_alt - 1);
    if (fl_in >= 0)
	fcntl(STDIN_FILENO, F_SETFL, fl_in);
    tcsetattr(STDIN_FILENO, TCSANOW, &raw_orig);
    raw_on = 0;
}
#endif /* !_WIN32 */

    static void
clear_screen_bufs(void)
{
    out_off = 0;
    out_len = 0;
    in_len = 0;
    alt_len = 0;
}

    static void
sup_attach(int id, int redraw)
{
    sup_sess_T	*old = sup_find(attached_id);
    sup_sess_T	*s = sup_find(id);

    if (s == NULL)
	return;
    if (old != NULL && old != s)
    {
	flag_set(&old->p.forward, 0);
	mu_lock(old);
	old->head = 0;
	old->len = 0;
	old->wake_posted = 0;
	mu_broadcast(old);
	mu_unlock(old);
    }
    clear_screen_bufs();
    flag_set(&s->p.forward, 0);
    mu_lock(s);
    s->head = 0;
    s->len = 0;
    s->wake_posted = 0;
    mu_broadcast(s);
    mu_unlock(s);
    flag_set(&s->p.forward, 1);
    attached_id = id;
    if (redraw)
    {
#ifndef _WIN32
	redraw_one(s);
#else
	if (s->p.conpty != NULL && pResizePseudoConsole != NULL)
	{
	    COORD	sz;

	    sz.X = (SHORT)host_cols;
	    sz.Y = (SHORT)host_rows;
	    pResizePseudoConsole(s->p.conpty, sz);
	}
#endif
    }
    sup_broadcast();
}

    static void
attach_other(int dead_id)
{
    int		i, best = 0, best_below = 0;

    for (i = 0; i < SUP_MAX; ++i)
    {
	if (!sess[i].alive)
	    continue;
	if (best == 0 || sess[i].id < best)
	    best = sess[i].id;
	if (sess[i].id < dead_id && sess[i].id > best_below)
	    best_below = sess[i].id;
    }
    if (best_below != 0)
	sup_attach(best_below, 1);
    else if (best != 0)
	sup_attach(best, 1);
    else
	stop_loop = 1;
}

    static void
sup_note_death(sup_sess_T *s)
{
    int		id;
    sup_job_T	rm;

    if (s == NULL || !s->alive)
	return;
    id = s->id;
#ifndef _WIN32
    /* The editor is already reaped.  Signal its group, not the pid: the pid
     * can be recycled, and the agent and shell still share the group. */
    if (s->p.pid > 1)
    {
	kill(-s->p.pid, SIGKILL);
	s->p.pid = -1;
    }
    if (s->link >= 0 && links[s->link].used)
	; /* caller drained the socket first */
    stop_reader(s);
#else
    flag_set(&s->p.stop, 1);
    if (s->thread_live && s->p.thread != NULL)
    {
	CancelSynchronousIo(s->p.thread);
	WaitForSingleObject(s->p.thread, 2000);
	CloseHandle(s->p.thread);
	s->p.thread = NULL;
	s->thread_live = 0;
    }
    if (s->p.in_write != NULL)
    {
	CloseHandle(s->p.in_write);
	s->p.in_write = NULL;
    }
    if (s->p.out_read != NULL)
    {
	CloseHandle(s->p.out_read);
	s->p.out_read = NULL;
    }
    if (s->p.conpty != NULL && pClosePseudoConsole != NULL)
    {
	pClosePseudoConsole(s->p.conpty);
	s->p.conpty = NULL;
    }
    if (s->p.job != NULL)
    {
	TerminateJobObject(s->p.job, 1);
	CloseHandle(s->p.job);
	s->p.job = NULL;
    }
    if (s->p.proc != NULL)
    {
	TerminateProcess(s->p.proc, 1);
	CloseHandle(s->p.proc);
	s->p.proc = NULL;
    }
#endif
    if (s->link >= 0)
	link_close(&links[s->link]);
    free(s->ring);
    s->ring = NULL;
    s->alive = 0;
    /* Session 1 is the directory aVim was started in.  It is never removed.
     * A later session loses its worktree only after an explicit close.
     * Any other end keeps the files and drops the owner, so the next start
     * can offer them even while this parent is still running. */
    if (id > 1 && s->worktree[0] != '\0')
    {
	if (s->closing)
	{
	    memset(&rm, 0, sizeof rm);
	    rm.kind = JOB_REMOVE;
	    rm.req_id = attached_id;
	    snprintf(rm.path, sizeof rm.path, "%s", s->worktree);
	    snprintf(rm.branch, sizeof rm.branch, "%s", s->branch);
	    snprintf(rm.cwd, sizeof rm.cwd, "%s", start_cwd);
	    enqueue_job(&rm);
	}
	else
	    drop_owner(s->worktree);
    }
    s->id = 0;
    s->worktree[0] = '\0';
    s->accent[0] = '\0';
    s->branch[0] = '\0';
    if (attached_id == id)
	attach_other(id);
    else
	sup_broadcast();
    if (!any_alive())
	stop_loop = 1;
}

#ifndef _WIN32
    static void
consider_dead(sup_sess_T *s)
{
    int		st;
    pid_t	p;

    if (!s->alive || s->p.pid <= 0)
	return;
    p = waitpid(s->p.pid, &st, WNOHANG);
    if (p == 0)
	return;
    if (s->link >= 0 && links[s->link].used)
    {
	/* CLOSE may already be in the socket.  Read it before deciding. */
	char	buf[1024];
	ssize_t	n;

	for (;;)
	{
	    n = recv(links[s->link].fd, buf, sizeof buf, MSG_DONTWAIT);
	    if (n < 0)
		break;
	    if (n == 0)
		break;
	    if (links[s->link].in_len + (size_t)n >= sizeof links[s->link].in)
	    {
		link_close(&links[s->link]);
		break;
	    }
	    memcpy(links[s->link].in + links[s->link].in_len, buf, (size_t)n);
	    links[s->link].in_len += (size_t)n;
	}
	if (links[s->link].used)
	    link_consume(&links[s->link]);
    }
    sup_note_death(s);
}
#endif

/* The line handlers are below, after the command parser.  Forwarding the
 * drain into the parser keeps CLOSE visible before the child is reaped. */

static void sup_on_line(sup_link_T *L, char *line);

    static void
link_consume(sup_link_T *L)
{
    char	*nl;
    size_t	rest;

    if (L == NULL || !L->used)
	return;
    L->in[L->in_len] = '\0';
    while ((nl = strchr(L->in, '\n')) != NULL)
    {
	char	saved;

	*nl = '\0';
	if (nl > L->in && nl[-1] == '\r')
	    nl[-1] = '\0';
	saved = '\0';
	(void)saved;
	sup_on_line(L, L->in);
	if (!L->used)
	    return;
	rest = L->in_len - (size_t)(nl + 1 - L->in);
	memmove(L->in, nl + 1, rest);
	L->in_len = rest;
	L->in[L->in_len] = '\0';
    }
}

    static long
parent_pid(void)
{
#ifdef _WIN32
    return (long)GetCurrentProcessId();
#else
    return (long)getpid();
#endif
}

    static void
write_owner(const char *path)
{
    char	owner[SUP_PATH];
    FILE	*fp;

    if (path == NULL || path[0] == '\0')
	return;
    snprintf(owner, sizeof owner, "%s.owner", path);
    fp = fopen(owner, "w");
    if (fp == NULL)
	return;
    fprintf(fp, "%ld\n", parent_pid());
    fclose(fp);
}

    static void
drop_owner(const char *path)
{
    char	owner[SUP_PATH];

    if (path == NULL || path[0] == '\0')
	return;
    snprintf(owner, sizeof owner, "%s.owner", path);
    remove(owner);
}

    static void
stale_drop(int id)
{
    int		i;

    if (id < 2)
	return;
    for (i = 0; i < stale_n; ++i)
	if (stale[i].id == id)
	    stale[i].pending = 0;
}

    static int
owner_alive(const char *path)
{
    char	owner[SUP_PATH];
    FILE	*fp;
    long	pid;

    snprintf(owner, sizeof owner, "%s.owner", path);
    fp = fopen(owner, "r");
    if (fp == NULL)
	return 0;
    if (fscanf(fp, "%ld", &pid) != 1)
    {
	fclose(fp);
	return 0;
    }
    fclose(fp);
    if (pid <= 1 || pid == parent_pid())
	return 0;
#ifdef _WIN32
    {
	HANDLE	h = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE,
								(DWORD)pid);

	if (h == NULL)
	    return 0;
	CloseHandle(h);
	return 1;
    }
#else
    if (kill((pid_t)pid, 0) != 0)
	return 0;
# ifdef __linux__
    {
	char	cmd[64];
	char	buf[512];
	ssize_t	n;
	int	fd, i;

	snprintf(cmd, sizeof cmd, "/proc/%ld/cmdline", pid);
	fd = open(cmd, O_RDONLY);
	if (fd < 0)
	    return 0;
	n = read(fd, buf, sizeof buf);
	close(fd);
	if (n <= 0)
	    return 0;
	for (i = 0; i + 4 <= (int)n; ++i)
	    if (memcmp(buf + i, "avim", 4) == 0)
		return 1;
	return 0;
    }
# else
    return 1;
# endif
#endif
}

    static void
stale_add(const char *dir, int id)
{
    int		i;
    char	path[SUP_PATH];

    if (id < 2 || id > 100000 || stale_n >= SUP_MAX)
	return;
    for (i = 0; i < stale_n; ++i)
	if (stale[i].id == id)
	    return;
    snprintf(path, sizeof path, "%s/session-%d", dir, id);
    /* The directory aVim was started in is Session 1.  It is not a leftover
     * to restore or delete, even when that directory is itself a worktree. */
    {
	size_t	n = strlen(path);

	if (strncmp(start_cwd, path, n) == 0
		&& (start_cwd[n] == '\0' || start_cwd[n] == '/'
						|| start_cwd[n] == '\\'))
	    return;
    }
    if (owner_alive(path))
	return;
    stale[stale_n].id = id;
    stale[stale_n].pending = 1;
    snprintf(stale[stale_n].path, sizeof stale[stale_n].path, "%s", path);
    snprintf(stale[stale_n].branch, sizeof stale[stale_n].branch,
	    "avim/session-%d", id);
    ++stale_n;
}

    static void
stale_consider(const char *dir, const char *name)
{
    const char	*p;
    int		id = 0;

    if (strncmp(name, "session-", 8) != 0)
	return;
    p = name + 8;
    if (*p == '\0')
	return;
    while (*p >= '0' && *p <= '9')
    {
	id = id * 10 + (*p - '0');
	++p;
    }
    if (*p != '\0')
	return;
    stale_add(dir, id);
}

    static void
scan_names(const char *look, const char *sessions)
{
#ifdef _WIN32
    char		pat[SUP_PATH];
    WIN32_FIND_DATAA	fd;
    HANDLE		h;

    snprintf(pat, sizeof pat, "%s\\*", look);
    h = FindFirstFileA(pat, &fd);
    if (h == INVALID_HANDLE_VALUE)
	return;
    do
	stale_consider(sessions, fd.cFileName);
    while (FindNextFileA(h, &fd));
    FindClose(h);
#else
    DIR			*d;
    struct dirent	*de;

    d = opendir(look);
    if (d == NULL)
	return;
    while ((de = readdir(d)) != NULL)
	stale_consider(sessions, de->d_name);
    closedir(d);
#endif
}

    static void
scan_stale(void)
{
    char	root[SUP_PATH];
    char	err[512];
    char	parent[SUP_PATH];
    char	base[256];
    char	dir[SUP_PATH];
    char	refs[SUP_PATH];
    size_t	u = 0;
    int		i;

    stale_n = 0;
    stale_answered = 0;
    stale_msg[0] = '\0';
    if (resolve_main(start_cwd, root, sizeof root, err, sizeof err) != 0)
	return;
    if (main_root[0] == '\0')
	snprintf(main_root, sizeof main_root, "%s", root);
    dirname_of(root, parent, sizeof parent);
    basename_of(root, base, sizeof base);
    snprintf(dir, sizeof dir, "%s/%s.sessions", parent, base);
    scan_names(dir, dir);
    snprintf(refs, sizeof refs, "%s/.git/refs/heads/avim", root);
    scan_names(refs, dir);
    if (stale_n == 0)
	return;
    u += (size_t)snprintf(stale_msg + u, sizeof stale_msg - u, "STALE\n");
    for (i = 0; i < stale_n && u + 64 < sizeof stale_msg; ++i)
	u += (size_t)snprintf(stale_msg + u, sizeof stale_msg - u,
		"%d\tSession %d\n", stale[i].id, stale[i].id);
    if (u + 5 < sizeof stale_msg)
	snprintf(stale_msg + u, sizeof stale_msg - u, "END\n");
}

    static int
path_exists(const char *path)
{
#ifdef _WIN32
    return GetFileAttributesA(path) != INVALID_FILE_ATTRIBUTES;
#else
    return access(path, F_OK) == 0;
#endif
}

    static int
spawn_existing(int id, const char *accent, const char *path, const char *branch)
{
    sup_sess_T	*s = sup_slot();

    if (s == NULL || id < 2)
	return 0;
    memset(s, 0, sizeof *s);
    s->id = id;
    s->link = -1;
#ifdef _WIN32
    s->p.in_write = NULL;
    s->p.out_read = NULL;
    s->p.proc = NULL;
    s->p.job = NULL;
    s->p.conpty = NULL;
#else
    s->p.master = -1;
    s->p.pid = -1;
#endif
    snprintf(s->name, sizeof s->name, "Session %d", id);
    snprintf(s->accent, sizeof s->accent, "%s", accent);
    snprintf(s->worktree, sizeof s->worktree, "%s", path);
    snprintf(s->branch, sizeof s->branch, "%s", branch);
    if (!sup_spawn(s))
    {
	s->id = 0;
	s->alive = 0;
	return 0;
    }
    write_owner(path);
    stale_drop(id);
    return 1;
}

    static void
cmd_restore(sup_link_T *L)
{
    sup_sess_T	*s;
    int		i, any = 0;

    if (L->idx < 0 || stale_answered)
	return;
    s = &sess[L->idx];
    if (!s->alive || s->id != 1)
	return;
    stale_answered = 1;
    for (i = 0; i < stale_n; ++i)
    {
	if (!stale[i].pending)
	    continue;
	if (path_exists(stale[i].path))
	{
	    char	accent[16];

	    pick_accent(accent, sizeof accent);
	    if (!spawn_existing(stale[i].id, accent, stale[i].path,
							stale[i].branch))
		err_to(1, "aVim: could not restore the session");
	    else
		any = 1;
	}
	else
	{
	    sup_job_T	j;

	    memset(&j, 0, sizeof j);
	    j.kind = JOB_ADOPT;
	    j.req_id = 1;
	    j.new_id = stale[i].id;
	    pick_accent(j.accent, sizeof j.accent);
	    snprintf(j.cwd, sizeof j.cwd, "%s", start_cwd);
	    snprintf(j.path, sizeof j.path, "%s", stale[i].path);
	    snprintf(j.branch, sizeof j.branch, "%s", stale[i].branch);
	    enqueue_job(&j);
	}
    }
    if (any)
	sup_broadcast();
}

    static void
cmd_discard(sup_link_T *L)
{
    sup_sess_T	*s;
    int		i;

    if (L->idx < 0 || stale_answered)
	return;
    s = &sess[L->idx];
    if (!s->alive || s->id != 1)
	return;
    stale_answered = 1;
    for (i = 0; i < stale_n; ++i)
    {
	sup_job_T	j;

	if (!stale[i].pending)
	    continue;
	memset(&j, 0, sizeof j);
	j.kind = JOB_REMOVE;
	j.req_id = 1;
	j.new_id = stale[i].id;
	snprintf(j.cwd, sizeof j.cwd, "%s", start_cwd);
	snprintf(j.path, sizeof j.path, "%s", stale[i].path);
	snprintf(j.branch, sizeof j.branch, "%s", stale[i].branch);
	enqueue_job(&j);
    }
}

    static void
cmd_create(sup_link_T *L)
{
    sup_sess_T	*s;
    sup_job_T	j;

    if (L->idx < 0 || L->idx >= SUP_MAX)
	return;
    s = &sess[L->idx];
    if (!s->alive)
	return;
    if (q_count >= SUP_MAX || (job_live && q_count >= SUP_MAX - 1))
    {
	link_want_err(L, "aVim: a session is already being created");
	return;
    }
    memset(&j, 0, sizeof j);
    j.kind = JOB_ADD;
    j.req_id = s->id;
    j.new_id = next_id();
    if (j.new_id > 100000)
    {
	link_want_err(L, "aVim: too many sessions");
	return;
    }
    snprintf(j.cwd, sizeof j.cwd, "%s", s->worktree);
    pick_accent(j.accent, sizeof j.accent);
    enqueue_job(&j);
}

    static void
cmd_attach(sup_link_T *L, const char *arg)
{
    int		id = atoi(arg);

    if (sup_find(id) == NULL)
    {
	link_want_err(L, "aVim: that session is not running");
	return;
    }
    if (id != attached_id)
	sup_attach(id, 1);
}

    static void
cmd_close(sup_link_T *L)
{
    sup_sess_T	*s;

    if (L->idx < 0)
	return;
    s = &sess[L->idx];
    if (!s->alive)
	return;
    if (s->id <= 1)
    {
	link_want_err(L, "aVim: Session 1 stays open");
	return;
    }
    s->closing = 1;
}

    static void
sup_on_line(sup_link_T *L, char *line)
{
    if (L->idx < 0)
    {
	int		id = 0;
	char		got[80];
	sup_sess_T	*s;
	int		i;

	if (sscanf(line, "HELLO %d %79s", &id, got) != 2 || !tok_eq(got))
	{
	    link_close(L);
	    return;
	}
	s = sup_find(id);
	if (s == NULL || s->link >= 0)
	{
	    link_close(L);
	    return;
	}
	for (i = 0; i < SUP_MAX; ++i)
	    if (&sess[i] == s)
		L->idx = i;
	s->link = (int)(L - links);
	if (s->id == 1 && stale_n > 0 && !stale_answered)
	    link_want_stale(L);
	link_want_table(L);
	return;
    }
    if (strcmp(line, "CREATE") == 0)
	cmd_create(L);
    else if (strncmp(line, "ATTACH ", 7) == 0)
	cmd_attach(L, line + 7);
    else if (strcmp(line, "CLOSE") == 0)
	cmd_close(L);
    else if (strcmp(line, "RESTORE") == 0)
	cmd_restore(L);
    else if (strcmp(line, "DISCARD") == 0)
	cmd_discard(L);
    else if (strcmp(line, "SYNC") == 0)
	link_want_table(L);
}

    static sup_link_T *
link_new(sup_fd_T fd)
{
    int		i;
    int		one = 1;

    for (i = 0; i < SUP_LINK; ++i)
	if (!links[i].used)
	    break;
    if (i == SUP_LINK)
    {
	fd_close(fd);
	return NULL;
    }
    memset(&links[i], 0, sizeof links[i]);
    links[i].used = 1;
    links[i].fd = fd;
    links[i].idx = -1;
    links[i].out = malloc(SUP_TABLE);
    if (links[i].out == NULL)
    {
	links[i].used = 0;
	fd_close(fd);
	return NULL;
    }
    set_cloexec(fd);
    set_nonblock(fd);
#ifdef _WIN32
    setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, (char *)&one, sizeof one);
#else
    setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, sizeof one);
#endif
    return &links[i];
}

    static void
link_read(sup_link_T *L)
{
    char	buf[1024];

    if (!L->used)
	return;
    for (;;)
    {
#ifdef _WIN32
	int	n = recv(L->fd, buf, (int)sizeof buf, 0);
#else
	ssize_t	n = recv(L->fd, buf, sizeof buf, 0);
#endif
	if (n < 0)
	{
#ifdef _WIN32
	    if (WSAGetLastError() == WSAEWOULDBLOCK)
		return;
#else
	    if (errno == EINTR)
		continue;
	    if (errno == EAGAIN || errno == EWOULDBLOCK)
		return;
#endif
	    link_close(L);
	    return;
	}
	if (n == 0)
	{
	    link_close(L);
	    return;
	}
	if (L->in_len + (size_t)n >= sizeof L->in)
	{
	    link_close(L);
	    return;
	}
	memcpy(L->in + L->in_len, buf, (size_t)n);
	L->in_len += (size_t)n;
	link_consume(L);
	if (!L->used)
	    return;
    }
}

    static void
host_write_all(const char *s, size_t n)
{
    while (n > 0)
    {
#ifdef _WIN32
	HANDLE	out = GetStdHandle(STD_OUTPUT_HANDLE);
	DWORD	w = 0;

	if (!WriteFile(out, s, (DWORD)n, &w, NULL) || w == 0)
	    return;
#else
	ssize_t	w = write(STDOUT_FILENO, s, n);

	if (w < 0)
	{
	    if (errno == EINTR)
		continue;
	    return;
	}
	if (w == 0)
	    return;
#endif
	s += w;
	n -= (size_t)w;
    }
}

/* Vim's t_ti / t_te.  Dropped only on the way to the host. */
    static int
alt_strip_seq(const char *s, size_t n, int *complete)
{
    static const char *seq[] = {
	"\033[?1049h", "\033[?1049l",
	"\033[?1047h", "\033[?1047l",
	"\033[?47h", "\033[?47l",
	NULL
    };
    int		i;

    *complete = 0;
    for (i = 0; seq[i] != NULL; ++i)
    {
	size_t	sl = strlen(seq[i]);

	if (n <= sl && memcmp(s, seq[i], n) == 0)
	{
	    if (n == sl)
		*complete = 1;
	    return 1;
	}
    }
    return 0;
}

    static void
alt_emit(char c)
{
    if (out_len < sizeof outbuf)
	outbuf[out_len++] = c;
}

    static void
alt_feed(char c)
{
    int		complete = 0;

    if (alt_len >= sizeof alt_hold)
    {
	size_t	i;

	alt_emit(alt_hold[0]);
	for (i = 1; i < alt_len; ++i)
	    alt_hold[i - 1] = alt_hold[i];
	--alt_len;
    }
    alt_hold[alt_len++] = c;
    for (;;)
    {
	if (alt_len == 0)
	    return;
	if (alt_strip_seq(alt_hold, alt_len, &complete))
	{
	    if (complete)
		alt_len = 0;
	    return;
	}
	alt_emit(alt_hold[0]);
	if (alt_len == 1)
	{
	    alt_len = 0;
	    return;
	}
	memmove(alt_hold, alt_hold + 1, alt_len - 1);
	--alt_len;
    }
}

    static void
pull_attached(void)
{
    sup_sess_T	*s = sup_find(attached_id);
    char	chunk[4096];

    if (s == NULL)
	return;
    if (out_off > 0)
    {
	if (out_len > out_off)
	    memmove(outbuf, outbuf + out_off, out_len - out_off);
	out_len -= out_off;
	out_off = 0;
    }
    mu_lock(s);
    while (s->len > 0 && out_len + sizeof alt_hold < sizeof outbuf)
    {
	size_t	n = s->len;
	size_t	i;
	size_t	room = sizeof outbuf - out_len - sizeof alt_hold;

	if (n > sizeof chunk)
	    n = sizeof chunk;
	if (n > room)
	    n = room;
	if (n == 0)
	    break;
	ring_read(s, chunk, n);
	for (i = 0; i < n; ++i)
	    alt_feed(chunk[i]);
    }
    if (s->len == 0)
	s->wake_posted = 0;
    mu_broadcast(s);
    mu_unlock(s);
}

    static void
flush_output(void)
{
#ifndef _WIN32
    while (out_off < out_len)
    {
	ssize_t	n = write(STDOUT_FILENO, outbuf + out_off, out_len - out_off);

	if (n < 0)
	{
	    if (errno == EINTR)
		continue;
	    if (errno == EAGAIN || errno == EWOULDBLOCK)
		return;
	    stop_loop = 1;
	    return;
	}
	out_off += (size_t)n;
    }
    out_off = 0;
    out_len = 0;
#else
    while (out_off < out_len)
    {
	DWORD	n = 0;
	HANDLE	out = GetStdHandle(STD_OUTPUT_HANDLE);

	if (!WriteFile(out, outbuf + out_off, (DWORD)(out_len - out_off), &n, NULL))
	{
	    stop_loop = 1;
	    return;
	}
	if (n == 0)
	    return;
	out_off += n;
    }
    out_off = 0;
    out_len = 0;
#endif
}

    static void
flush_input(void)
{
    sup_sess_T	*s = sup_find(attached_id);

    if (s == NULL || in_len == 0)
	return;
#ifndef _WIN32
    while (in_len > 0)
    {
	ssize_t	n = write(s->p.master, inbuf, in_len);

	if (n < 0)
	{
	    if (errno == EINTR)
		continue;
	    if (errno == EAGAIN || errno == EWOULDBLOCK)
		return;
	    return;
	}
	memmove(inbuf, inbuf + n, in_len - (size_t)n);
	in_len -= (size_t)n;
    }
#else
    if (s->p.in_write == NULL)
	return;
    while (in_len > 0)
    {
	DWORD	n = 0;

	if (!WriteFile(s->p.in_write, inbuf, (DWORD)in_len, &n, NULL))
	    return;
	if (n == 0)
	    return;
	memmove(inbuf, inbuf + n, in_len - n);
	in_len -= n;
    }
#endif
}

    static void
read_stdin(void)
{
#ifndef _WIN32
    char	buf[4096];

    for (;;)
    {
	ssize_t	n;

	if (in_len > sizeof inbuf - sizeof buf)
	    return;
	n = read(STDIN_FILENO, buf, sizeof buf);
	if (n < 0)
	{
	    if (errno == EINTR)
		continue;
	    return;
	}
	if (n == 0)
	{
	    stop_loop = 1;
	    return;
	}
	memcpy(inbuf + in_len, buf, (size_t)n);
	in_len += (size_t)n;
	flush_input();
    }
#else
    (void)0;
#endif
}

#ifndef _WIN32
    static int
open_listen(void)
{
    int			fd;
    struct sockaddr_in	addr;
    socklen_t		len = sizeof addr;
    int			one = 1;

    fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0)
	return -1;
    setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, sizeof one);
    memset(&addr, 0, sizeof addr);
    addr.sin_family = AF_INET;
    addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    addr.sin_port = 0;
    if (bind(fd, (struct sockaddr *)&addr, sizeof addr) != 0
	    || listen(fd, 16) != 0)
    {
	close(fd);
	return -1;
    }
    if (getsockname(fd, (struct sockaddr *)&addr, &len) != 0)
    {
	close(fd);
	return -1;
    }
    sup_port = ntohs(addr.sin_port);
    set_cloexec(fd);
    set_nonblock(fd);
    return fd;
}

    static int
make_pipe(int *rd, int *wr)
{
    int		p[2];

    if (pipe(p) < 0)
	return -1;
    set_cloexec(p[0]);
    set_cloexec(p[1]);
    set_nonblock(p[0]);
    set_nonblock(p[1]);
    *rd = p[0];
    *wr = p[1];
    return 0;
}

    static void
read_host_size(void)
{
    struct winsize	ws;

    if (ioctl(STDIN_FILENO, TIOCGWINSZ, &ws) == 0
	    && ws.ws_row > 0 && ws.ws_col > 0)
    {
	host_rows = ws.ws_row;
	host_cols = ws.ws_col;
    }
}

    static void
kill_pid(pid_t pid, int sig)
{
    if (pid <= 0)
	return;
    kill(pid, sig);
    /* The child called setsid(), so its agent is in that process group. */
    if (pid > 1)
	kill(-pid, sig);
}

    static void
kill_children(void)
{
    int		i;

    for (i = 0; i < SUP_MAX; ++i)
	if (sess[i].alive && sess[i].p.pid > 0)
	    kill_pid(sess[i].p.pid, SIGTERM);
    for (i = 0; i < 20; ++i)
    {
	int	left = 0;
	int	k;

	for (k = 0; k < SUP_MAX; ++k)
	{
	    int	st;

	    if (!sess[k].alive || sess[k].p.pid <= 0)
		continue;
	    if (waitpid(sess[k].p.pid, &st, WNOHANG) == 0)
		++left;
	    else if (sess[k].p.pid > 1)
	    {
		kill(-sess[k].p.pid, SIGKILL);
		sess[k].p.pid = -1;
	    }
	}
	if (left == 0)
	    break;
	poll(NULL, 0, 10);
    }
    for (i = 0; i < SUP_MAX; ++i)
	if (sess[i].alive && sess[i].p.pid > 0)
	    kill_pid(sess[i].p.pid, SIGKILL);
}

    static void
parent_give_up(void)
{
    struct sigaction	sa;

    if (wake_rd >= 0)
	close(wake_rd);
    if (wake_wr >= 0)
	close(wake_wr);
    if (sig_rd >= 0)
	close(sig_rd);
    if (sig_wr >= 0)
	close(sig_wr);
    if (job_rd >= 0)
	close(job_rd);
    if (job_wr >= 0)
	close(job_wr);
    if (listen_fd >= 0)
	close(listen_fd);
    wake_rd = wake_wr = sig_rd = sig_wr = job_rd = job_wr = listen_fd = -1;
    free(table_buf);
    table_buf = NULL;
    memset(&sa, 0, sizeof sa);
    sa.sa_handler = SIG_DFL;
    sigemptyset(&sa.sa_mask);
    sigaction(SIGCHLD, &sa, NULL);
    sigaction(SIGWINCH, &sa, NULL);
    sigaction(SIGTERM, &sa, NULL);
    sigaction(SIGHUP, &sa, NULL);
    sigaction(SIGINT, &sa, NULL);
    sigaction(SIGQUIT, &sa, NULL);
    sigaction(SIGUSR1, &sa, NULL);
    signal(SIGPIPE, SIG_DFL);
}

    static void
parent_unix(int argc, char **argv)
{
    sup_sess_T	*s;
    int		i;

    g_argc = argc;
    g_argv = argv;
    if (!self_exe(argv[0]))
	return;
    if (getcwd(start_cwd, sizeof start_cwd) == NULL)
	return;
    scan_stale();
    read_host_size();
    make_token();
    table_buf = malloc(SUP_TABLE);
    if (table_buf == NULL)
	return;
    if (make_pipe(&wake_rd, &wake_wr) < 0
	    || make_pipe(&sig_rd, &sig_wr) < 0
	    || make_pipe(&job_rd, &job_wr) < 0)
    {
	parent_give_up();
	return;
    }
    listen_fd = open_listen();
    if (listen_fd < 0)
    {
	parent_give_up();
	return;
    }
    sup_signals();
    s = sup_slot();
    if (s == NULL)
    {
	parent_give_up();
	return;
    }
    memset(s, 0, sizeof *s);
    s->id = 1;
    s->link = -1;
    s->p.master = -1;
    s->p.pid = -1;
    snprintf(s->name, sizeof s->name, "Session 1");
    snprintf(s->worktree, sizeof s->worktree, "%s", start_cwd);
    attached_id = 1;
    if (!sup_spawn(s))
    {
	parent_give_up();
	return;
    }
    raw_enter();
    while (!stop_loop)
    {
	struct pollfd	pf[SUP_LINK + 8];
	int		nf = 0;
	int		stdin_slot, out_slot, wake_slot, sig_slot, job_slot;
	int		listen_slot;
	int		link_slot[SUP_LINK];
	int		pr;

	pull_attached();
	flush_output();
	flush_input();
	stdin_slot = nf;
	pf[nf].fd = STDIN_FILENO;
	pf[nf].events = (in_len < sizeof inbuf / 2) ? POLLIN : 0;
	pf[nf].revents = 0;
	++nf;
	out_slot = -1;
	if (out_off < out_len)
	{
	    out_slot = nf;
	    pf[nf].fd = STDOUT_FILENO;
	    pf[nf].events = POLLOUT;
	    pf[nf].revents = 0;
	    ++nf;
	}
	wake_slot = nf;
	pf[nf].fd = wake_rd;
	pf[nf].events = POLLIN;
	pf[nf].revents = 0;
	++nf;
	sig_slot = nf;
	pf[nf].fd = sig_rd;
	pf[nf].events = POLLIN;
	pf[nf].revents = 0;
	++nf;
	job_slot = nf;
	pf[nf].fd = job_rd;
	pf[nf].events = POLLIN;
	pf[nf].revents = 0;
	++nf;
	listen_slot = nf;
	pf[nf].fd = listen_fd;
	pf[nf].events = POLLIN;
	pf[nf].revents = 0;
	++nf;
	for (i = 0; i < SUP_LINK; ++i)
	{
	    link_slot[i] = -1;
	    if (!links[i].used)
		continue;
	    link_slot[i] = nf;
	    pf[nf].fd = links[i].fd;
	    pf[nf].events = POLLIN;
	    if (links[i].out_off < links[i].out_len)
		pf[nf].events |= POLLOUT;
	    pf[nf].revents = 0;
	    ++nf;
	}
	pr = poll(pf, nf, -1);
	if (pr < 0)
	{
	    if (errno == EINTR)
		continue;
	    break;
	}
	if (pf[stdin_slot].revents & (POLLHUP | POLLERR | POLLNVAL))
	    stop_loop = 1;
	if (pf[stdin_slot].revents & POLLIN)
	    read_stdin();
	if (out_slot >= 0 && (pf[out_slot].revents & POLLOUT))
	    flush_output();
	if (pf[sig_slot].revents & POLLIN)
	{
	    char	b[64];
	    ssize_t	n;
	    int		fatal = 0, winch = 0, chld = 0;

	    while ((n = read(sig_rd, b, sizeof b)) > 0)
	    {
		ssize_t	k;

		for (k = 0; k < n; ++k)
		{
		    if (b[k] == 'h' || b[k] == 't')
			fatal = 1;
		    else if (b[k] == 'w')
			winch = 1;
		    else if (b[k] == 'c')
			chld = 1;
		}
	    }
	    if (winch)
		resize_all();
	    if (chld)
	    {
		for (i = 0; i < SUP_MAX; ++i)
		    if (sess[i].alive)
			consider_dead(&sess[i]);
	    }
	    if (fatal)
		stop_loop = 1;
	}
	if (pf[wake_slot].revents & POLLIN)
	{
	    char	b[64];

	    while (read(wake_rd, b, sizeof b) > 0)
		;
	    for (i = 0; i < SUP_MAX; ++i)
		if (sess[i].alive && flag_get(&sess[i].p.eof_flag))
		    consider_dead(&sess[i]);
	}
	if (pf[job_slot].revents & POLLIN)
	{
	    char	b[32];

	    while (read(job_rd, b, sizeof b) > 0)
		;
	    if (job_live)
		finish_job();
	}
	if (pf[listen_slot].revents & POLLIN)
	{
	    for (;;)
	    {
		int	fd = accept(listen_fd, NULL, NULL);

		if (fd < 0)
		    break;
		(void)link_new(fd);
	    }
	}
	for (i = 0; i < SUP_LINK; ++i)
	{
	    if (link_slot[i] < 0)
		continue;
	    if (pf[link_slot[i]].revents & (POLLERR | POLLHUP | POLLNVAL))
	    {
		if (pf[link_slot[i]].revents & POLLIN)
		    link_read(&links[i]);
		if (links[i].used
			&& (pf[link_slot[i]].revents & (POLLERR | POLLNVAL)))
		    link_close(&links[i]);
	    }
	    else
	    {
		if (pf[link_slot[i]].revents & POLLIN)
		    link_read(&links[i]);
		if (links[i].used && (pf[link_slot[i]].revents & POLLOUT))
		    link_try_send(&links[i]);
	    }
	}
	if (!any_alive())
	    stop_loop = 1;
    }
    kill_children();
    for (i = 0; i < SUP_MAX; ++i)
	if (sess[i].thread_live || sess[i].alive)
	    sup_note_death(&sess[i]);
    drain_jobs();
    raw_leave();
    if (listen_fd >= 0)
	close(listen_fd);
    exit(0);
}
#endif /* unix parent */

#ifdef _WIN32
    static unsigned __stdcall
win_reader(void *arg)
{
    sup_sess_T	*s = arg;
    char	buf[SUP_READ];

    for (;;)
    {
	DWORD	n = 0;

	if (flag_get(&s->p.stop))
	    break;
	if (!ReadFile(s->p.out_read, buf, sizeof buf, &n, NULL))
	    break;
	if (n == 0)
	    break;
	if (!flag_get(&s->p.forward))
	    continue;
	sup_enqueue(s, buf, n);
    }
    flag_set(&s->p.eof_flag, 1);
    sup_wake();
    return 0;
}

    static int
load_conpty(void)
{
    if (pCreatePseudoConsole != NULL)
	return 1;
    conpty_dll = GetModuleHandleA("kernel32.dll");
    if (conpty_dll == NULL)
	return 0;
    pCreatePseudoConsole = (fn_create_pseudo_console)
	GetProcAddress(conpty_dll, "CreatePseudoConsole");
    pResizePseudoConsole = (fn_resize_pseudo_console)
	GetProcAddress(conpty_dll, "ResizePseudoConsole");
    pClosePseudoConsole = (fn_close_pseudo_console)
	GetProcAddress(conpty_dll, "ClosePseudoConsole");
    return pCreatePseudoConsole != NULL && pResizePseudoConsole != NULL
	&& pClosePseudoConsole != NULL;
}

    static int
win_self(void)
{
    DWORD	n = GetModuleFileNameA(NULL, exe_path, sizeof exe_path);

    return n > 0 && n < sizeof exe_path;
}

    static void
win_size(void)
{
    CONSOLE_SCREEN_BUFFER_INFO	info;

    if (GetConsoleScreenBufferInfo(GetStdHandle(STD_OUTPUT_HANDLE), &info))
    {
	int	rows = info.srWindow.Bottom - info.srWindow.Top + 1;
	int	cols = info.srWindow.Right - info.srWindow.Left + 1;

	if (rows > 0 && cols > 0)
	{
	    host_rows = rows;
	    host_cols = cols;
	}
    }
}

static SOCKET	win_listen = INVALID_SOCKET;

    static int
open_listen_win2(void)
{
    SOCKET		fd;
    struct sockaddr_in	addr;
    int			len = sizeof addr;
    int			one = 1;
    WSADATA		wsa;
    u_long		nb = 1;

    if (WSAStartup(MAKEWORD(2, 2), &wsa) != 0)
	return -1;
    fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd == INVALID_SOCKET)
	return -1;
    setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, (char *)&one, sizeof one);
    memset(&addr, 0, sizeof addr);
    addr.sin_family = AF_INET;
    addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    addr.sin_port = 0;
    if (bind(fd, (struct sockaddr *)&addr, sizeof addr) != 0
	    || listen(fd, 16) != 0)
    {
	closesocket(fd);
	return -1;
    }
    if (getsockname(fd, (struct sockaddr *)&addr, &len) != 0)
    {
	closesocket(fd);
	return -1;
    }
    sup_port = ntohs(addr.sin_port);
    ioctlsocket(fd, FIONBIO, &nb);
    win_listen = fd;
    listen_fd = fd;
    return 0;
}

    static char *
win_cmdline(void)
{
    size_t	u = 0, cap = 32768;
    char	*cmd = malloc(cap);
    int		i;

    if (cmd == NULL)
	return NULL;
    cmd[0] = '\0';
    for (i = 0; i < g_argc && u + 3 < cap; ++i)
    {
	const char	*a = g_argv[i];
	int		quote = strchr(a, ' ') != NULL || a[0] == '\0';

	if (u > 0)
	    cmd[u++] = ' ';
	if (quote)
	    cmd[u++] = '"';
	while (*a != '\0' && u + 2 < cap)
	{
	    if (*a == '"')
		cmd[u++] = '\\';
	    cmd[u++] = *a++;
	}
	if (quote)
	    cmd[u++] = '"';
	cmd[u] = '\0';
    }
    if (u + 20 < cap)
    {
	memcpy(cmd + u, " --avim-session", 16);
	u += 15;
	cmd[u] = '\0';
    }
    return cmd;
}

    static int
sup_spawn(sup_sess_T *s)
{
    HANDLE	in_r = NULL, in_w = NULL, out_r = NULL, out_w = NULL;
    HPCON	hpc = NULL;
    COORD	sz;
    STARTUPINFOEXA	si;
    SIZE_T	attr = 0;
    PROCESS_INFORMATION pi;
    SECURITY_ATTRIBUTES sa;
    char	*cmd;
    char	*env;
    BOOL	ok;

    if (!load_conpty())
	return 0;
    s->ring = malloc(SUP_RING);
    if (s->ring == NULL)
	return 0;
    memset(&sa, 0, sizeof sa);
    sa.nLength = sizeof sa;
    sa.bInheritHandle = TRUE;
    if (!CreatePipe(&in_r, &in_w, &sa, 0) || !CreatePipe(&out_r, &out_w, &sa, 0))
    {
	free(s->ring);
	s->ring = NULL;
	return 0;
    }
    SetHandleInformation(in_w, HANDLE_FLAG_INHERIT, 0);
    SetHandleInformation(out_r, HANDLE_FLAG_INHERIT, 0);
    sz.X = (SHORT)host_cols;
    sz.Y = (SHORT)host_rows;
    if (FAILED(pCreatePseudoConsole(sz, in_r, out_w, 0, &hpc)))
    {
	CloseHandle(in_r); CloseHandle(in_w);
	CloseHandle(out_r); CloseHandle(out_w);
	free(s->ring);
	s->ring = NULL;
	return 0;
    }
    CloseHandle(in_r);
    CloseHandle(out_w);
    cmd = win_cmdline();
    if (cmd == NULL)
    {
	pClosePseudoConsole(hpc);
	CloseHandle(in_w);
	CloseHandle(out_r);
	free(s->ring);
	s->ring = NULL;
	return 0;
    }
    memset(&si, 0, sizeof si);
    si.StartupInfo.cb = sizeof si;
    InitializeProcThreadAttributeList(NULL, 1, 0, &attr);
    si.lpAttributeList = malloc(attr);
    if (si.lpAttributeList == NULL
	    || !InitializeProcThreadAttributeList(si.lpAttributeList, 1, 0, &attr)
	    || !UpdateProcThreadAttribute(si.lpAttributeList, 0,
		PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE, hpc, sizeof hpc, NULL, NULL))
    {
	free(cmd);
	if (si.lpAttributeList != NULL)
	    free(si.lpAttributeList);
	pClosePseudoConsole(hpc);
	CloseHandle(in_w);
	CloseHandle(out_r);
	free(s->ring);
	s->ring = NULL;
	return 0;
    }
    /* Environment: inherit, after setting the session variables on this
     * thread only for the duration of CreateProcess.  The worker is not
     * running during spawn (spawn is on the main thread between jobs). */
    {
	char	id[32], port[32];

	snprintf(id, sizeof id, "%d", s->id);
	snprintf(port, sizeof port, "%d", sup_port);
	SetEnvironmentVariableA("AVIM_SESSION_ID", id);
	SetEnvironmentVariableA("AVIM_SESSION_NAME", s->name);
	SetEnvironmentVariableA("AVIM_SESSION_ACCENT", s->accent);
	SetEnvironmentVariableA("AVIM_SESSION_PORT", port);
	SetEnvironmentVariableA("AVIM_SESSION_TOKEN", token);
    }
    (void)env;
    memset(&pi, 0, sizeof pi);
    ok = CreateProcessA(exe_path, cmd, NULL, NULL, FALSE,
	    EXTENDED_STARTUPINFO_PRESENT, NULL, s->worktree,
	    &si.StartupInfo, &pi);
    SetEnvironmentVariableA("AVIM_SESSION_ID", NULL);
    SetEnvironmentVariableA("AVIM_SESSION_NAME", NULL);
    SetEnvironmentVariableA("AVIM_SESSION_ACCENT", NULL);
    SetEnvironmentVariableA("AVIM_SESSION_PORT", NULL);
    SetEnvironmentVariableA("AVIM_SESSION_TOKEN", NULL);
    DeleteProcThreadAttributeList(si.lpAttributeList);
    free(si.lpAttributeList);
    free(cmd);
    if (!ok)
    {
	pClosePseudoConsole(hpc);
	CloseHandle(in_w);
	CloseHandle(out_r);
	free(s->ring);
	s->ring = NULL;
	return 0;
    }
    CloseHandle(pi.hThread);
    s->p.job = CreateJobObject(NULL, NULL);
    if (s->p.job != NULL && !AssignProcessToJobObject(s->p.job, pi.hProcess))
    {
	CloseHandle(s->p.job);
	s->p.job = NULL;
    }
    mu_init(s);
    flag_set(&s->p.forward, s->id == attached_id);
    flag_set(&s->p.stop, 0);
    flag_set(&s->p.eof_flag, 0);
    s->p.proc = pi.hProcess;
    s->p.in_write = in_w;
    s->p.out_read = out_r;
    s->p.conpty = hpc;
    s->p.thread = (HANDLE)_beginthreadex(NULL, 0, win_reader, s, 0, NULL);
    if (s->p.thread == NULL)
    {
	if (s->p.job != NULL)
	{
	    TerminateJobObject(s->p.job, 1);
	    CloseHandle(s->p.job);
	    s->p.job = NULL;
	}
	TerminateProcess(pi.hProcess, 1);
	CloseHandle(pi.hProcess);
	pClosePseudoConsole(hpc);
	CloseHandle(in_w);
	CloseHandle(out_r);
	free(s->ring);
	s->ring = NULL;
	return 0;
    }
    s->alive = 1;
    s->thread_live = 1;
    return 1;
}

    static void
win_encode_key(KEY_EVENT_RECORD *k)
{
    char	buf[32];
    int		n = 0;
    int		mod = 1;
    WCHAR	ch;

    if (!k->bKeyDown)
	return;
    if (k->dwControlKeyState & SHIFT_PRESSED)
	mod += 1;
    if (k->dwControlKeyState & (LEFT_ALT_PRESSED | RIGHT_ALT_PRESSED))
	mod += 2;
    if (k->dwControlKeyState & (LEFT_CTRL_PRESSED | RIGHT_CTRL_PRESSED))
	mod += 4;
    ch = k->uChar.UnicodeChar;
    if (ch == 0)
    {
	const char	*seq = NULL;

	switch (k->wVirtualKeyCode)
	{
	    case VK_UP: seq = "A"; break;
	    case VK_DOWN: seq = "B"; break;
	    case VK_RIGHT: seq = "C"; break;
	    case VK_LEFT: seq = "D"; break;
	    case VK_HOME: seq = "H"; break;
	    case VK_END: seq = "F"; break;
	    default: break;
	}
	if (seq != NULL)
	{
	    if (mod == 1)
		n = sprintf(buf, "\033[%s", seq);
	    else
		n = sprintf(buf, "\033[1;%d%s", mod, seq);
	}
	else if (k->wVirtualKeyCode == VK_DELETE)
	    n = sprintf(buf, "\033[3~");
	else if (k->wVirtualKeyCode == VK_INSERT)
	    n = sprintf(buf, "\033[2~");
	else if (k->wVirtualKeyCode == VK_PRIOR)
	    n = sprintf(buf, "\033[5~");
	else if (k->wVirtualKeyCode == VK_NEXT)
	    n = sprintf(buf, "\033[6~");
	else if (k->wVirtualKeyCode >= VK_F1 && k->wVirtualKeyCode <= VK_F4)
	    n = sprintf(buf, "\033O%c", 'P' + (k->wVirtualKeyCode - VK_F1));
	else if (k->wVirtualKeyCode >= VK_F5 && k->wVirtualKeyCode <= VK_F12)
	{
	    static const int fk[] = {15, 17, 18, 19, 20, 21, 23, 24};

	    n = sprintf(buf, "\033[%d~", fk[k->wVirtualKeyCode - VK_F5]);
	}
    }
    else if (ch == L'\r')
	n = sprintf(buf, "\r");
    else if (ch == L'\t')
	n = sprintf(buf, "\t");
    else if (ch == 0x1b)
	n = sprintf(buf, "\033");
    else if (ch < 0x80)
    {
	buf[0] = (char)ch;
	n = 1;
    }
    else
    {
	/* UTF-8 for the BMP character ConPTY will hand to the child. */
	if (ch < 0x800)
	{
	    buf[0] = (char)(0xc0 | (ch >> 6));
	    buf[1] = (char)(0x80 | (ch & 0x3f));
	    n = 2;
	}
	else
	{
	    buf[0] = (char)(0xe0 | (ch >> 12));
	    buf[1] = (char)(0x80 | ((ch >> 6) & 0x3f));
	    buf[2] = (char)(0x80 | (ch & 0x3f));
	    n = 3;
	}
    }
    if (n > 0 && in_len + (size_t)n < sizeof inbuf)
    {
	memcpy(inbuf + in_len, buf, (size_t)n);
	in_len += (size_t)n;
	flush_input();
    }
}

    static void
win_read_console(void)
{
    INPUT_RECORD	rec[16];
    DWORD		n = 0, i;

    if (!ReadConsoleInputW(con_in, rec, 16, &n))
	return;
    for (i = 0; i < n; ++i)
    {
	if (rec[i].EventType == WINDOW_BUFFER_SIZE_EVENT)
	{
	    int	k;

	    win_size();
	    for (k = 0; k < SUP_MAX; ++k)
	    {
		COORD	sz;

		if (!sess[k].alive || sess[k].p.conpty == NULL)
		    continue;
		sz.X = (SHORT)host_cols;
		sz.Y = (SHORT)host_rows;
		pResizePseudoConsole(sess[k].p.conpty, sz);
	    }
	}
	else if (rec[i].EventType == KEY_EVENT)
	    win_encode_key(&rec[i].Event.KeyEvent);
    }
}

    static BOOL WINAPI
win_ctrl(DWORD type)
{
    if (type == CTRL_C_EVENT || type == CTRL_BREAK_EVENT
	    || type == CTRL_CLOSE_EVENT || type == CTRL_SHUTDOWN_EVENT)
    {
	stop_loop = 1;
	if (wake_event != NULL)
	    SetEvent(wake_event);
	return TRUE;
    }
    return FALSE;
}

    static void
parent_win(int argc, char **argv)
{
    sup_sess_T	*s;
    int		i;

    g_argc = argc;
    g_argv = argv;
    if (!win_self() || !load_conpty())
	return;
    if (GetCurrentDirectoryA(sizeof start_cwd, start_cwd) == 0)
	return;
    scan_stale();
    win_size();
    make_token();
    table_buf = malloc(SUP_TABLE);
    if (table_buf == NULL)
	return;
    wake_event = CreateEvent(NULL, FALSE, FALSE, NULL);
    if (wake_event == NULL)
	return;
    if (open_listen_win2() != 0)
	return;
    s = sup_slot();
    if (s == NULL)
	return;
    memset(s, 0, sizeof *s);
    s->id = 1;
    s->link = -1;
    snprintf(s->name, sizeof s->name, "Session 1");
    snprintf(s->worktree, sizeof s->worktree, "%s", start_cwd);
    attached_id = 1;
    if (!sup_spawn(s))
    {
	closesocket(win_listen);
	win_listen = INVALID_SOCKET;
	return;
    }
    con_in = GetStdHandle(STD_INPUT_HANDLE);
    GetConsoleMode(con_in, &con_in_mode);
    GetConsoleMode(GetStdHandle(STD_OUTPUT_HANDLE), &con_out_mode);
    SetConsoleMode(GetStdHandle(STD_OUTPUT_HANDLE),
	    con_out_mode | ENABLE_VIRTUAL_TERMINAL_PROCESSING);
    host_write_all("\033[?1049h", 8);
    SetConsoleMode(con_in, ENABLE_WINDOW_INPUT | ENABLE_EXTENDED_FLAGS);
    SetConsoleCtrlHandler(win_ctrl, TRUE);
    con_raw = 1;
    while (!stop_loop)
    {
	HANDLE	wait[SUP_MAX + 2];
	int	nw = 0;
	int	map[SUP_MAX + 2];
	DWORD	wr;
	WSAPOLLFD	pf[SUP_LINK + 1];
	int	np = 0;
	int	pi[SUP_LINK + 1];

	pull_attached();
	flush_output();
	flush_input();
	wait[nw] = wake_event;
	map[nw] = -1;
	++nw;
	wait[nw] = con_in;
	map[nw] = -2;
	++nw;
	for (i = 0; i < SUP_MAX && nw < SUP_MAX + 2; ++i)
	{
	    if (!sess[i].alive || sess[i].p.proc == NULL)
		continue;
	    wait[nw] = sess[i].p.proc;
	    map[nw] = i;
	    ++nw;
	}
	/* Sockets are serviced with a zero timeout poll so a blocked console
	 * wait is not the only way a CREATE arrives.  The wait below wakes
	 * on output, keys, or a child exit.  A socket is also checked every
	 * wake, and WSAPoll with 0 ms never sleeps. */
	np = 0;
	if (win_listen != INVALID_SOCKET)
	{
	    pf[np].fd = win_listen;
	    pf[np].events = POLLIN;
	    pf[np].revents = 0;
	    pi[np] = -1;
	    ++np;
	}
	for (i = 0; i < SUP_LINK; ++i)
	{
	    if (!links[i].used)
		continue;
	    pf[np].fd = links[i].fd;
	    pf[np].events = POLLIN;
	    if (links[i].out_off < links[i].out_len)
		pf[np].events |= POLLOUT;
	    pf[np].revents = 0;
	    pi[np] = i;
	    ++np;
	}
	if (np > 0)
	    WSAPoll(pf, np, 0);
	for (i = 0; i < np; ++i)
	{
	    if (pi[i] < 0 && (pf[i].revents & POLLIN))
	    {
		for (;;)
		{
		    SOCKET	fd = accept(win_listen, NULL, NULL);

		    if (fd == INVALID_SOCKET)
			break;
		    (void)link_new(fd);
		}
	    }
	    else if (pi[i] >= 0)
	    {
		if (pf[i].revents & POLLIN)
		    link_read(&links[pi[i]]);
		if (links[pi[i]].used && (pf[i].revents & POLLOUT))
		    link_try_send(&links[pi[i]]);
	    }
	}
	if (job_live)
	{
	    if (!job_threaded
		    || WaitForSingleObject(job_thread, 0) == WAIT_OBJECT_0)
		finish_job();
	}
	wr = WaitForMultipleObjects(nw, wait, FALSE, np > 0 ? 10 : INFINITE);
	if (wr == WAIT_TIMEOUT)
	    continue;
	if (wr >= WAIT_OBJECT_0 && wr < WAIT_OBJECT_0 + (DWORD)nw)
	{
	    int	which = map[wr - WAIT_OBJECT_0];

	    if (which == -2)
		win_read_console();
	    else if (which >= 0)
	    {
		int	st = 0;

		GetExitCodeProcess(sess[which].p.proc, (DWORD *)&st);
		if (sess[which].link >= 0)
		    link_read(&links[sess[which].link]);
		sup_note_death(&sess[which]);
	    }
	    else
	    {
		for (i = 0; i < SUP_MAX; ++i)
		    if (sess[i].alive && flag_get(&sess[i].p.eof_flag))
		    {
			if (sess[i].link >= 0)
			    link_read(&links[sess[i].link]);
			sup_note_death(&sess[i]);
		    }
	    }
	}
	if (!any_alive())
	    stop_loop = 1;
    }
    for (i = 0; i < SUP_MAX; ++i)
	if (sess[i].alive && sess[i].p.proc != NULL)
	    TerminateProcess(sess[i].p.proc, 1);
    for (i = 0; i < SUP_MAX; ++i)
	if (sess[i].alive)
	    sup_note_death(&sess[i]);
    drain_jobs();
    alt_len = 0;
    out_off = 0;
    out_len = 0;
    host_write_all("\033[?1049l\033[?25h\033[0m", 18);
    if (con_raw)
    {
	SetConsoleMode(con_in, con_in_mode);
	SetConsoleMode(GetStdHandle(STD_OUTPUT_HANDLE), con_out_mode);
    }
    if (win_listen != INVALID_SOCKET)
	closesocket(win_listen);
    exit(0);
}
#endif

/* --- entry -------------------------------------------------------------- */

    static int
base_is(const char *argv0, const char *name)
{
    const char	*base = argv0;
    const char	*slash = strrchr(argv0, '/');
#ifdef _WIN32
    const char	*b = strrchr(argv0, '\\');

    if (b != NULL && (slash == NULL || b > slash))
	slash = b;
#endif
    if (slash != NULL)
	base = slash + 1;
    return strcmp(base, name) == 0;
}

    static int
sup_skip(int argc, char **argv)
{
    int		i;
    int		end = 0;

    if (getenv("AVIM_SESSION_ID") != NULL)
	return 1;
#ifdef _WIN32
    {
	HANDLE	in = GetStdHandle(STD_INPUT_HANDLE);
	HANDLE	out = GetStdHandle(STD_OUTPUT_HANDLE);
	DWORD	mode;

	if (!GetConsoleMode(in, &mode) || !GetConsoleMode(out, &mode))
	    return 1;
    }
#else
    if (!isatty(STDIN_FILENO) || !isatty(STDOUT_FILENO))
	return 1;
#endif
    if (argc > 0 && (base_is(argv[0], "ex") || base_is(argv[0], "exim")
		|| base_is(argv[0], "gvim") || base_is(argv[0], "gview")))
	return 1;
    for (i = 1; i < argc; ++i)
    {
	const char	*a = argv[i];

	if (end)
	    continue;
	if (strcmp(a, "--") == 0)
	{
	    end = 1;
	    continue;
	}
	if (strcmp(a, "--avim-session") == 0
		|| strcmp(a, "--not-a-term") == 0
		|| strcmp(a, "--stdio-channel") == 0
		|| strcmp(a, "--version") == 0
		|| strcmp(a, "--help") == 0
		|| strcmp(a, "--serverlist") == 0
		|| strcmp(a, "--serversend") == 0
		|| strncmp(a, "--remote", 8) == 0)
	    return 1;
	if (a[0] == '-' && a[1] != '\0' && a[1] != '-')
	{
	    const char	*p;

	    for (p = a + 1; *p != '\0'; ++p)
	    {
		if (*p == 'e' || *p == 'E' || *p == 's' || *p == 'g'
			|| *p == 'h' || *p == '?')
		    return 1;
		/* -u, -c, -T, -S, -w and similar take the rest or the next
		 * argument.  They are not a reason to stay a single process. */
		if (*p == 'u' || *p == 'c' || *p == 'T' || *p == 'S'
			|| *p == 'w' || *p == 'W' || *p == 'q')
		    break;
	    }
	}
	if (strcmp(a, "-") == 0)
	    return 1;
    }
    return 0;
}

    void
avimsup_strip(int *argc, char ***argvp)
{
    int		i, j;
    char	**argv = *argvp;

    for (i = 1, j = 1; i < *argc; ++i)
    {
	if (strcmp(argv[i], "--avim-session") == 0)
	    continue;
	argv[j++] = argv[i];
    }
    argv[j] = NULL;
    *argc = j;
}

    void
avimsup_maybe_run(int argc, char **argv)
{
    if (sup_skip(argc, argv))
	return;
#ifndef _WIN32
    parent_unix(argc, argv);
#else
    parent_win(argc, argv);
#endif
}
