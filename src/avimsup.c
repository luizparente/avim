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
 * A later session is named by the user, and the name is its git branch.  The
 * worktree directory is "session-N".  Which branch belongs to which directory
 * is kept in the branch's own section of the repository config, git removes
 * that section together with the branch.  A branch "avim/session-N" without
 * such a record is from a session that was not named.
 *
 * A later session loses its worktree only when the user confirms that:
 * closing that session, or quitting all of aVim without keeping the
 * sessions.  Session 1 is the directory aVim was started in, and that
 * directory stays.  A crash, a signal or a closed terminal stops the
 * processes and leaves later worktrees on disk.  The next start offers
 * to restore them, keep them for later or delete them.
 *
 * Quitting all of aVim is coordinated here.  Every session says what it has
 * not written, git says what removing each worktree would lose, the session
 * that was asked shows that, and nothing is removed unless the session
 * whose worktree it is has exited on its own.
 *
 * ":startserver" gives the sessions to another device, see avimserver.c.  The
 * server is one more child, it is only there while it is used.  It gets the
 * table of the sessions, and asks for what an editor asks for here: a new
 * session, or to close one.  Every editor shows a dialog meanwhile.
 */

#define _GNU_SOURCE

#include "avimsup.h"
#include "avimcomp.h"
#include "avimagent.h"
#include "avimserver.h"
#include "avimpreview.h"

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
/* An older SDK does not know the pseudo console.  Same fallbacks as
 * terminal.c and os_win32.c. */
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
# ifndef ENABLE_VIRTUAL_TERMINAL_INPUT
#  define ENABLE_VIRTUAL_TERMINAL_INPUT 0x0200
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
#  include <libproc.h>
#  include <mach-o/dyld.h>
# endif
# include <sys/ioctl.h>
# include <sys/select.h>
# include <sys/socket.h>
# include <sys/stat.h>
# include <sys/time.h>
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
/* macOS has no MSG_NOSIGNAL.  SIGPIPE is ignored in the parent, and
 * SO_NOSIGPIPE is set on every link there. */
# ifndef MSG_NOSIGNAL
#  define MSG_NOSIGNAL	0
# endif
extern char **environ;
#endif

#define SUP_MAX		32
#define SUP_RING	(256 * 1024)
#define SUP_READ	(64 * 1024)
#define SUP_PATH	4096
#define SUP_TABLE	(256 * 1024)
#define SUP_LINK	(SUP_MAX + 4)
#define SUP_LINE	(64 * 1024)	/* longest line from a session */
#define SUP_EXEC	(60 * 1024)	/* longest command to run on exit */
#define SUP_NAME	128		/* a session name, it is a branch */
#define SUP_MARKS	(64 * 1024)	/* the recorded names, from git */
#define SUP_MARK	"avimsession"	/* "branch.<name>.avimsession" */
#define SUP_UNSAVED	2048		/* the unsaved names of a session */
#define SUP_INFO	(SUP_TABLE - 1)	/* what a delete would lose */
#define SUP_REPORT	4096		/* printed after the screen is back */

/* A session that is on the screen for less than this was passed by, not looked
 * at.  In milliseconds. */
#define SUP_GLANCE	1000

/* How long a session has, in milliseconds. */
#define SUP_WAIT_JOBS	30000	/* to finish being created or removed */
#define SUP_WAIT_REPORT	3000	/* to say what it has not written */
#define SUP_WAIT_SAVE	10000	/* to write it */
#define SUP_WAIT_EXIT	5000	/* to leave */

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
    int		stop_rd;		/* the reader selects on this and master */
    int		stop_wr;
    sup_thr_T	thread;
} sup_plat_T;
#endif

/* What the agent of a session does, AGENT_LOOK is only used in the table. */
enum {
    AGENT_NONE = 0,
    AGENT_IDLE,
    AGENT_BUSY,
    AGENT_LOOK
};

typedef struct {
    int		id;
    int		alive;
    int		closing;
    int		thread_live;
    int		link;			/* index into links, -1 if none */
    char	name[SUP_NAME];
    char	accent[16];
    char	worktree[SUP_PATH];
    char	branch[SUP_NAME];
    int		restored;		/* from a worktree left on disk */
    int		show_list;		/* show the sessions once it says HELLO */
    int		reported;		/* answered PREPARE or SAVE */
    int		running;		/* its agent runs */
    int		comments;		/* not sent to its agent */
    int		left;			/* BYE: it is exiting on its own */
    int		doomed;			/* remove its worktree once it left */
    char	unsaved[SUP_UNSAVED];	/* names, tab separated */
    int		agent;			/* AGENT_NONE, _IDLE or _BUSY */
    int		look;			/* it stopped while nobody saw it */
    long	added;			/* lines, against HEAD */
    long	deleted;
    long	fresh;			/* files that git does not track */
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
    char	in[SUP_LINE];
    size_t	in_len;
    char	*out;
    size_t	out_off;
    size_t	out_len;
    int		need_table;
    int		need_stale;
    int		need_info;
    int		need_serve;
    char	err[512];
    size_t	err_len;
} sup_link_T;

enum {
    JOB_ADD = 1,
    JOB_REMOVE = 2,
    JOB_ADOPT = 3,
    JOB_INSPECT = 4
};

/* Worktrees left on disk when a previous parent was killed.  Session 1 asks
 * once, at startup, whether to restore them.  pending keeps the id reserved
 * until the worktree is running again or the remove has finished. */
typedef struct {
    int		id;
    int		pending;
    char	path[SUP_PATH];
    char	branch[SUP_NAME];
    int		partial;	/* a remove was interrupted */
} stale_T;

static stale_T	stale[SUP_MAX];
static int	stale_n;
static int	stale_answered;
static char	stale_msg[8192];
static char		*stale_marks;	/* only while scan_stale() runs */

typedef struct {
    int		kind;
    int		req_id;
    int		new_id;
    char	cwd[SUP_PATH];
    char	path[SUP_PATH];
    char	branch[SUP_NAME];
    char	accent[16];
    char	main_root[SUP_PATH];
    char	err[512];
    int		ok;
} sup_job_T;

/* What removing the worktree of a session would lose.  Filled by the main
 * thread, the counts by a job.  Not touched while that job waits or runs. */
typedef struct {
    int		id;
    int		running;
    int		comments;
    int		noreply;
    char	name[SUP_NAME];
    char	path[SUP_PATH];
    char	branch[SUP_NAME];
    char	unsaved[SUP_UNSAVED];
    int		live;		/* an editor runs in it */
    long	files;		/* not committed, -1 when it is not known */
    long	commits;	/* on no branch that stays, -1: not known */
} risk_T;

static risk_T	risk[SUP_MAX];
static int	risk_n;
static int	inspecting;	/* a JOB_INSPECT waits or runs */
static int	stale_asked;	/* "STALEINFO" waits for that job */
static char	info_msg[SUP_INFO];

/* Quitting all of aVim. */
enum {
    QUIT_NONE = 0,
    QUIT_WAIT,		/* for sessions that are being made or removed */
    QUIT_ASK,		/* for what each session has not written */
    QUIT_INSPECT,	/* for git */
    QUIT_SHOWN,		/* the dialog is up */
    QUIT_SAVE,		/* for the other sessions to write */
    QUIT_CHECK,		/* git again, before anything is deleted */
    QUIT_EXIT		/* for the sessions to leave */
};

/* What the dialog showed, by session number. */
typedef struct {
    int		id;
    long	files;
    long	commits;
} shown_T;

static int	quit_state;
static int	quit_from;	/* the session that was asked to quit */
static int	quit_seq;	/* tells an old answer from a new one */
static int	quit_delete;
static long	quit_until;	/* in sup_now() time */
static shown_T	shown[SUP_MAX];
static int	shown_n;
static char	exit_report[SUP_REPORT];
static char	sess_dir[SUP_PATH];	/* "<repository>.sessions" */
static char	git_common[SUP_PATH];	/* the git directory */

static sup_sess_T	sess[SUP_MAX];
static sup_link_T	links[SUP_LINK];
static sup_job_T	job;
static sup_job_T	jobq[SUP_MAX];
static int		job_live;
static int		job_threaded;
static int		q_head, q_tail, q_count;
static sup_thr_T	job_thread;

static int		attached_id;
static long		attached_at;	/* in sup_now() time */
static int		attached_look;	/* it had "look" set then */
static int		host_rows = 24;
static int		host_cols = 80;
static int		sup_port;
static int		stop_loop;
static int		exit_status;	/* what Session 1 exited with */
/* ":updatefromsource": a session asks the parent to run a command in the
 * terminal in place of the parent once that session has ended.  The editor
 * cannot do it itself: the parent would still be running the program the
 * command replaces. */
static char		exec_cmd[SUP_EXEC + 1];
static int		exec_session;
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
/* A synchronized frame is held until ESC [ ? 2026 l, so the host never sees
 * half of an Agent overlay.  The markers themselves still go to the host. */
static char		sync_hold[512 * 1024];
static size_t		sync_len;
static int		sync_on;
static char		sync_pref[8];
static size_t		sync_pref_len;
#ifdef _WIN32
static DWORD		sync_tick;
#else
static struct timeval	sync_tv;
#endif
static void		flush_output(void);
static void		sync_feed(char c);
static void		sync_timeout(void);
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
static HANDLE		sock_event;	/* every socket is selected on this */
static HANDLE		exit_event;	/* the parent finished its cleanup */
static UINT		con_in_cp, con_out_cp;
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
static long sup_now(void);
static void sup_note_death(sup_sess_T *s);
static void sup_pump_job(void);
static int sup_spawn(sup_sess_T *s);
static void link_consume(sup_link_T *L);
#ifndef _WIN32
static void kill_pid(pid_t pid, int sig);
static int make_pipe(int *rd, int *wr);
#endif
static void host_write_all(const char *s, size_t n);
static void drain_jobs(void);
static void scan_stale(void);
static void write_owner(const char *path);
static void drop_owner(const char *path);
static void stale_drop(int id);
static void job_inspect(void);
static void inspect_done(void);
static void quit_tick(void);
static int claim_session(const char *path);
static int owner_alive(const char *path);
static int path_inside(const char *inner, const char *outer);
static void report_add(const char *msg);

/* The server for another device. */
enum {
    SERVE_OFF = 0,
    SERVE_START,
    SERVE_UP,
    SERVE_FAILED
};

#define REQ_SERVE	(-1)	/* it asked for a job, not a session */

static int	serve_state;
static int	serve_view;	/* the session that the other device shows */
static int	serve_table;	/* the table changed */
static int	serve_closing[SUP_MAX];	/* sessions to close once they started */
static char	serve_msg[2048];
static void serve_build(void);
static void serve_put(const char *word, const char *msg);

/* Where session "s" keeps its tabs, "" outside a repository. */
    static void
state_path(const sup_sess_T *s, char *out, size_t outlen)
{
    out[0] = '\0';
    if (s->id > 1)
	snprintf(out, outlen, "%s.state", s->worktree);
    else if (sess_dir[0] != '\0')
	snprintf(out, outlen, "%s/session-1.state", sess_dir);
}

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
	char		wt[SUP_PATH];
	int		w;

	if (s == NULL)
	    continue;
	accent = s->accent[0] != '\0' ? s->accent : "-";
	/* A tab or a newline in a path would break the row. */
	snprintf(wt, sizeof wt, "%s", s->worktree);
	one_line(wt);
	w = snprintf(table_buf + u, SUP_TABLE - u,
		"%d\t%s\t%s\t%d\t%s\t%d\t%ld\t%ld\t%ld\n",
		s->id, s->name, accent, s->id == attached_id ? 1 : 0, wt,
		s->look ? AGENT_LOOK : s->agent,
		s->added, s->deleted, s->fresh);
	if (w < 0 || (size_t)w >= SUP_TABLE - u)
	{
	    table_buf[u] = '\0';	// that row did not fit
	    break;
	}
	u += (size_t)w;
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
    L->need_info = 0;
    L->need_serve = 0;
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
    if (L->need_info && info_msg[0] != '\0')
    {
	size_t	n = strlen(info_msg);

	if (n >= SUP_TABLE)
	    n = SUP_TABLE - 1;
	memcpy(L->out, info_msg, n);
	L->out_len = n;
	L->need_info = 0;
	link_try_send(L);
	return;
    }
    if (L->need_serve)
    {
	size_t	n;

	serve_build();
	n = strlen(serve_msg);
	memcpy(L->out, serve_msg, n);
	L->out_len = n;
	L->need_serve = 0;
	link_try_send(L);
	return;
    }
    if (L->need_table && table_buf != NULL)
    {
	size_t	n;

	/* Built now, so what is sent is the table as it is when it goes out.
	 * It was never built before the first HELLO, and the memory was not
	 * cleared: the first answer was empty by luck. */
	build_table();
	n = strlen(table_buf);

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

/* Queue one short line for a session. */
    static void
link_put(sup_link_T *L, const char *word, const char *msg)
{
    char	line[480];
    size_t	n;

    if (L == NULL || !L->used || L->out == NULL)
	return;
    snprintf(line, sizeof line, "%s %s\n", word, msg);
    n = strlen(line);
    if (L->err_len + n >= sizeof L->err)
	return;
    memcpy(L->err + L->err_len, line, n);
    L->err_len += n;
    if (L->out_len == 0)
	link_try_send(L);
}

    static void
link_want_err(sup_link_T *L, const char *msg)
{
    link_put(L, "ERR", msg);
}

/* Send what is in "info_msg". */
    static void
link_want_info(sup_link_T *L)
{
    if (L == NULL || !L->used || L->out == NULL)
	return;
    L->need_info = 1;
    if (L->out_len == 0 && L->err_len == 0)
	link_try_send(L);
}

    static void
sup_broadcast(void)
{
    int		i;

    serve_table = 1;
    for (i = 0; i < SUP_LINK; ++i)
	if (links[i].used && links[i].idx >= 0)
	    link_want_table(&links[i]);
}

    static void
err_to(int id, const char *msg)
{
    sup_sess_T	*s = sup_find(id);

    /* The user is at the other device. */
    serve_put("ERR", msg);
    if (id == REQ_SERVE)
	return;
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
/* A write whose result does not matter, such as a wake byte. */
    static void
sup_write_ignore(int fd, const void *buf, size_t n)
{
    ssize_t	r = write(fd, buf, n);

    (void)r;
}

/* Every descriptor of the parent is close-on-exec.  This closes what a
 * library may have left open, except "keep".  The limit is read once, before
 * any fork: sysconf() is not async-signal-safe. */
static int	close_lim = 1024;

    static void
child_closefds(int keep)
{
    int		fd;

    for (fd = 3; fd < close_lim; ++fd)
	if (fd != keep)
	    close(fd);
}

/*
 * Forked while other threads exist.  Only async-signal-safe calls run here,
 * then execve.  argv and envp were built by the parent before the fork.
 * The parent ignores SIGPIPE; an ignored signal survives exec, so every
 * disposition goes back to the default.  When the exec fails, errno is
 * written to "err_fd" (close-on-exec, so a good exec closes it unread).
 */
    static void
exec_child(const char *cwd, int stdin_fd, int stdout_fd, int stderr_fd,
	const char *file, char *const argv[], char *const envp[], int err_fd)
{
    sigset_t		set;
    struct sigaction	dfl;
    int			sigs[] = {SIGCHLD, SIGWINCH, SIGTERM, SIGHUP, SIGINT,
				    SIGQUIT, SIGPIPE, SIGUSR1};
    size_t		i;
    int			e;

    memset(&dfl, 0, sizeof dfl);
    dfl.sa_handler = SIG_DFL;
    sigemptyset(&dfl.sa_mask);
    for (i = 0; i < sizeof sigs / sizeof sigs[0]; ++i)
	sigaction(sigs[i], &dfl, NULL);
    sigemptyset(&set);
    sigprocmask(SIG_SETMASK, &set, NULL);
    if (cwd != NULL && cwd[0] != '\0' && chdir(cwd) != 0)
    {
	e = errno;
	if (err_fd >= 0)
	    sup_write_ignore(err_fd, &e, sizeof e);
	_exit(127);
    }
    if (stdin_fd >= 0)
	(void)dup2(stdin_fd, 0);
    if (stdout_fd >= 0)
	(void)dup2(stdout_fd, 1);
    if (stderr_fd >= 0)
	(void)dup2(stderr_fd, 2);
    child_closefds(err_fd);
    execve(file, argv, envp);
    e = errno;
    if (err_fd >= 0)
	sup_write_ignore(err_fd, &e, sizeof e);
    _exit(127);
}

/*
 * Run argv and wait.  Returns the exit status, or -1 when the program could
 * not run or was killed.  stdin is /dev/null.  What the program writes to
 * stdout is read into "out" (NUL terminated, cut when too long).  With
 * "merge" its stderr goes to the same pipe, otherwise it is dropped.  One
 * pipe, so a program that writes a lot cannot deadlock against a second one.
 */
    static int
run_capture(char *const argv[], const char *cwd, char *out, size_t outlen,
	int merge)
{
    int		p[2], errp[2], devnull, st = 0;
    pid_t	pid;
    size_t	got = 0;
    char	sink[512];
    int		e = 0;
    ssize_t	r;

    if (out != NULL && outlen > 0)
	out[0] = '\0';
    devnull = open("/dev/null", O_RDWR);
    if (devnull < 0)
	return -1;
    if (pipe(p) < 0)
    {
	close(devnull);
	return -1;
    }
    if (pipe(errp) < 0)
    {
	close(devnull);
	close(p[0]); close(p[1]);
	return -1;
    }
    set_cloexec(devnull);
    set_cloexec(p[0]); set_cloexec(p[1]);
    set_cloexec(errp[0]); set_cloexec(errp[1]);
    pid = fork();
    if (pid < 0)
    {
	close(devnull);
	close(p[0]); close(p[1]);
	close(errp[0]); close(errp[1]);
	return -1;
    }
    if (pid == 0)
	exec_child(cwd, devnull, p[1], merge ? p[1] : devnull, argv[0], argv,
							environ, errp[1]);
    close(devnull);
    close(p[1]);
    close(errp[1]);
    for (;;)
    {
	ssize_t	n = read(p[0], sink, sizeof sink);

	if (n < 0)
	{
	    if (errno == EINTR)
		continue;
	    break;
	}
	if (n == 0)
	    break;
	if (out != NULL && got + 1 < outlen)
	{
	    size_t	take = (size_t)n;

	    if (take > outlen - 1 - got)
		take = outlen - 1 - got;
	    memcpy(out + got, sink, take);
	    got += take;
	}
    }
    if (out != NULL && outlen > 0)
	out[got] = '\0';
    close(p[0]);
    do
	r = read(errp[0], &e, sizeof e);
    while (r < 0 && errno == EINTR);
    close(errp[0]);
    while (waitpid(pid, &st, 0) < 0)
    {
	if (errno != EINTR)
	    return -1;
    }
    if (r > 0)
	return -1;		// the program could not be started
    if (WIFEXITED(st))
	return WEXITSTATUS(st);
    return -1;
}
#else
/*
 * Append one argument to a command line the way CommandLineToArgvW and the C
 * runtime read it back: quote when it holds a space, tab or quote, double the
 * backslashes in front of a quote, escape each quote.  Returns 0 when it does
 * not fit.  "*up" is the length used so far.
 */
    static int
win_add_arg(char *cmd, size_t cap, size_t *up, const char *a)
{
    size_t	u = *up;
    size_t	k, bs;
    int		quote = a[0] == '\0' || strpbrk(a, " \t\n\v\"") != NULL;

#define WIN_PUT(c) do { if (u + 1 >= cap) return 0; cmd[u++] = (c); } while (0)
    if (u > 0)
	WIN_PUT(' ');
    if (!quote)
    {
	while (*a != '\0')
	    WIN_PUT(*a++);
    }
    else
    {
	WIN_PUT('"');
	for (;;)
	{
	    bs = 0;
	    while (*a == '\\')
	    {
		++a;
		++bs;
	    }
	    if (*a == '\0')
	    {
		for (k = 0; k < bs * 2; ++k)
		    WIN_PUT('\\');
		break;
	    }
	    if (*a == '"')
	    {
		for (k = 0; k < bs * 2 + 1; ++k)
		    WIN_PUT('\\');
		WIN_PUT('"');
		++a;
	    }
	    else
	    {
		for (k = 0; k < bs; ++k)
		    WIN_PUT('\\');
		WIN_PUT(*a++);
	    }
	}
	WIN_PUT('"');
    }
#undef WIN_PUT
    cmd[u] = '\0';
    *up = u;
    return 1;
}

/* See the other run_capture().  Same contract. */
    static int
run_capture(char *const argv[], const char *cwd, char *out, size_t outlen,
	int merge)
{
    SECURITY_ATTRIBUTES sa;
    HANDLE		rd = NULL, wr = NULL, nul;
    STARTUPINFOA	si;
    PROCESS_INFORMATION pi;
    char		cmd[SUP_PATH * 2];
    char		sink[512];
    size_t		u = 0, got = 0;
    int			i, code = -1;
    DWORD		n = 0, ec = 0;

    if (out != NULL && outlen > 0)
	out[0] = '\0';
    cmd[0] = '\0';
    for (i = 0; argv[i] != NULL; ++i)
	if (!win_add_arg(cmd, sizeof cmd, &u, argv[i]))
	    return -1;
    memset(&sa, 0, sizeof sa);
    sa.nLength = sizeof sa;
    sa.bInheritHandle = TRUE;
    nul = CreateFileA("NUL", GENERIC_READ | GENERIC_WRITE,
	    FILE_SHARE_READ | FILE_SHARE_WRITE, &sa, OPEN_EXISTING, 0, NULL);
    if (nul == INVALID_HANDLE_VALUE)
	return -1;
    if (!CreatePipe(&rd, &wr, &sa, 0))
    {
	CloseHandle(nul);
	return -1;
    }
    SetHandleInformation(rd, HANDLE_FLAG_INHERIT, 0);
    memset(&si, 0, sizeof si);
    si.cb = sizeof si;
    si.dwFlags = STARTF_USESTDHANDLES;
    si.hStdInput = nul;
    si.hStdOutput = wr;
    si.hStdError = merge ? wr : nul;
    memset(&pi, 0, sizeof pi);
    if (!CreateProcessA(NULL, cmd, NULL, NULL, TRUE, CREATE_NO_WINDOW,
			NULL, cwd, &si, &pi))
    {
	CloseHandle(rd);
	CloseHandle(wr);
	CloseHandle(nul);
	return -1;
    }
    CloseHandle(wr);
    CloseHandle(nul);
    CloseHandle(pi.hThread);
    for (;;)
    {
	if (!ReadFile(rd, sink, sizeof sink, &n, NULL) || n == 0)
	    break;
	if (out != NULL && got + 1 < outlen)
	{
	    size_t	take = n;

	    if (take > outlen - 1 - got)
		take = outlen - 1 - got;
	    memcpy(out + got, sink, take);
	    got += take;
	}
    }
    if (out != NULL && outlen > 0)
	out[got] = '\0';
    CloseHandle(rd);
    WaitForSingleObject(pi.hProcess, INFINITE);
    if (GetExitCodeProcess(pi.hProcess, &ec))
	code = (int)ec;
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
path_exists(const char *path)
{
#ifdef _WIN32
    return GetFileAttributesA(path) != INVALID_FILE_ATTRIBUTES;
#else
    return access(path, F_OK) == 0;
#endif
}

/* "..", "." and links resolved, so the sessions directory is never put
 * inside the repository when aVim starts in a subdirectory of it. */
    static void
path_canon(const char *in, char *out, size_t outlen)
{
#ifdef _WIN32
    DWORD	n = GetFullPathNameA(in, (DWORD)outlen, out, NULL);

    if (n == 0 || n >= outlen)
	snprintf(out, outlen, "%s", in);
#else
    char	*rp = outlen >= SUP_PATH ? realpath(in, out) : NULL;

    if (rp == NULL)
	snprintf(out, outlen, "%s", in);
#endif
}

/* Cut the trailing blanks and newlines of a program's message. */
    static void
trim_end(char *s)
{
    size_t	n = strlen(s);

    while (n > 0 && (s[n - 1] == '\n' || s[n - 1] == '\r'
				    || s[n - 1] == ' ' || s[n - 1] == '\t'))
	s[--n] = '\0';
}

    static int
is_abs_path(const char *p)
{
    return p[0] == '/' || p[0] == '\\'
	|| (isalpha((unsigned char)p[0]) && p[1] == ':');
}

/*
 * The main repository of "cwd": "out" is its working directory, "common" the
 * git directory shared by every worktree.  A linked worktree, a subdirectory
 * and a repository whose git directory is elsewhere all give the main one.
 */
    static int
resolve_main(const char *cwd, char *out, size_t outlen, char *common,
	size_t commonlen, char *err, size_t errlen)
{
    char	*argv[6];
    char	buf[SUP_PATH];
    char	joined[SUP_PATH * 2];
    char	cdir[SUP_PATH];
    char	base[256];
    char	*nl;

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
    if (run_capture(argv, cwd, buf, sizeof buf, 0) != 0)
    {
	snprintf(err, errlen, "aVim: not a git repository");
	return -1;
    }
    nl = strpbrk(buf, "\r\n");
    if (nl != NULL)
	*nl = '\0';
    if (buf[0] == '\0')
    {
	snprintf(err, errlen, "aVim: not a git repository");
	return -1;
    }
    if (!is_abs_path(buf))
    {
	snprintf(joined, sizeof joined, "%s/%s", cwd, buf);
	path_canon(joined, cdir, sizeof cdir);
    }
    else
	path_canon(buf, cdir, sizeof cdir);
    if (common != NULL)
	snprintf(common, commonlen, "%s", cdir);
    basename_of(cdir, base, sizeof base);
    if (strcmp(base, ".git") == 0)
	dirname_of(cdir, out, outlen);
    else
    {
	/* A git directory with another name (a submodule, a separate git
	 * directory): the working directory is what the user is in. */
	argv[4] = "--show-toplevel";
	if (run_capture(argv, cwd, buf, sizeof buf, 0) != 0)
	{
	    snprintf(err, errlen, "aVim: not a git repository");
	    return -1;
	}
	nl = strpbrk(buf, "\r\n");
	if (nl != NULL)
	    *nl = '\0';
	if (buf[0] == '\0')
	{
	    snprintf(err, errlen, "aVim: not a git repository");
	    return -1;
	}
	path_canon(buf, out, outlen);
    }
    return 0;
}

/* True when the branch exists.  A branch left by another parent counts. */
    static int
branch_exists(const char *cwd, const char *branch)
{
    char	*argv[8];
    char	ref[SUP_NAME + 32];

    snprintf(ref, sizeof ref, "refs/heads/%s", branch);
    argv[0] = git_exe;
    argv[1] = "-C";
    argv[2] = (char *)cwd;
    argv[3] = "show-ref";
    argv[4] = "--verify";
    argv[5] = "--quiet";
    argv[6] = ref;
    argv[7] = NULL;
    return run_capture(argv, cwd, NULL, 0, 1) == 0;
}

/* The branch of a session that was not named. */
    static void
default_branch(char *dst, size_t dstlen, int id)
{
    snprintf(dst, dstlen, "avim/session-%d", id);
}

/* What session "id" with "branch" is called. */
    static void
session_name(char *dst, size_t dstlen, int id, const char *branch)
{
    char	def[SUP_NAME];

    default_branch(def, sizeof def, id);
    if (strcmp(branch, def) == 0)
	snprintf(dst, dstlen, "Session %d", id);
    else
	snprintf(dst, dstlen, "%s", branch);
}

/* NULL when "name" can be the name of a new session, otherwise why not.  git
 * has the last word, see job_add(). */
    static const char *
name_problem(const char *name)
{
    static const char	reserved[] = "avim/session-";
    const char		*p;
    size_t		i;

    if (name[0] == '\0')
	return "aVim: a session needs a name";
    if (strlen(name) >= SUP_NAME)
	return "aVim: that session name is too long";
    /* A leading "-" would be read as an option of git. */
    if (name[0] == '-' || strcmp(name, "HEAD") == 0)
	return "aVim: not a valid branch name";
    for (p = name; *p != '\0'; ++p)
    {
	if ((unsigned char)*p <= ' ' || *p == 0x7f)
	    return "aVim: not a valid branch name";
#ifdef _WIN32
	/* git gets its arguments in the ANSI code page, the name is UTF-8. */
	if ((unsigned char)*p >= 0x80)
	    return "aVim: use an ASCII session name";
#endif
    }
    /* "avim/session-N" belongs to the sessions that were not named. */
    for (i = 0; reserved[i] != '\0'; ++i)
	if (tolower((unsigned char)name[i]) != reserved[i])
	    return NULL;
    for (p = name + i; isdigit((unsigned char)*p); ++p)
	;
    if (p != name + i && *p == '\0')
	return "aVim: that name is reserved";
    return NULL;
}

/* The recorded session names of the repository, one config entry per line.
 * The caller frees it.  NULL when there is no memory. */
    static char *
marks_read(const char *cwd)
{
    char	*argv[8];
    char	*out = malloc(SUP_MARKS);

    if (out == NULL)
	return NULL;
    argv[0] = git_exe;
    argv[1] = "-C";
    argv[2] = (char *)cwd;
    argv[3] = "config";
    argv[4] = "--local";
    argv[5] = "--get-regexp";
    argv[6] = "^branch\\..*\\." SUP_MARK "$";
    argv[7] = NULL;
    /* Exit status 1 means there are none. */
    if (run_capture(argv, cwd, out, SUP_MARKS, 0) != 0)
	out[0] = '\0';
    return out;
}

/* Take the next record from "*pp": a branch and the worktree of its session.
 * The line is "branch.<name>.avimsession <name> <path>".  git moves or copies
 * the section when the branch is renamed or copied, then the two names differ
 * and the record does not count: only a branch a session made is ever
 * removed.  Returns 0 at the end. */
    static int
marks_next(const char **pp, char *branch, size_t blen, char *path,
								size_t plen)
{
    static const char	suffix[] = "." SUP_MARK;
    const size_t	slen = sizeof suffix - 1;

    while (**pp != '\0')
    {
	const char	*line = *pp;
	const char	*end = strchr(line, '\n');
	const char	*sp, *name, *value;
	size_t		n, vn;

	if (end == NULL)
	{
	    /* A line that was cut off. */
	    *pp += strlen(line);
	    return 0;
	}
	*pp = end + 1;
	if (end > line && end[-1] == '\r')
	    --end;
	sp = memchr(line, ' ', (size_t)(end - line));
	if (sp == NULL || (size_t)(sp - line) <= 7 + slen
		|| strncmp(line, "branch.", 7) != 0
		|| strncmp(sp - slen, suffix, slen) != 0)
	    continue;
	name = line + 7;
	n = (size_t)(sp - slen - name);
	value = sp + 1;
	vn = (size_t)(end - value);
	if (n >= blen || vn <= n + 1 || vn - n - 1 >= plen
		|| strncmp(value, name, n) != 0 || value[n] != ' ')
	    continue;
	memcpy(branch, name, n);
	branch[n] = '\0';
	memcpy(path, value + n + 1, vn - n - 1);
	path[vn - n - 1] = '\0';
	if (name_problem(branch) != NULL)
	    continue;
	return 1;
    }
    return 0;
}

/* The branch recorded for the worktree "path".  Returns 0 when none is. */
    static int
marks_find(const char *marks, const char *path, char *branch, size_t blen)
{
    char	name[SUP_NAME];
    char	wt[SUP_PATH];
    const char	*p = marks;

    if (p == NULL)
	return 0;
    while (marks_next(&p, name, sizeof name, wt, sizeof wt))
	if (strcmp(wt, path) == 0)
	{
	    snprintf(branch, blen, "%s", name);
	    return 1;
	}
    return 0;
}

/* Record that "branch" is the session in "path". */
    static int
mark_write(const char *cwd, const char *branch, const char *path)
{
    char	*argv[8];
    char	key[SUP_NAME + 32];
    char	value[SUP_NAME + SUP_PATH + 2];

    snprintf(key, sizeof key, "branch.%s." SUP_MARK, branch);
    snprintf(value, sizeof value, "%s %s", branch, path);
    argv[0] = git_exe;
    argv[1] = "-C";
    argv[2] = (char *)cwd;
    argv[3] = "config";
    argv[4] = "--local";
    argv[5] = key;
    argv[6] = value;
    argv[7] = NULL;
    return run_capture(argv, cwd, NULL, 0, 1) == 0;
}

/* Forget the record of "branch", the branch stays. */
    static void
mark_drop(const char *cwd, const char *branch)
{
    char	*argv[8];
    char	key[SUP_NAME + 32];

    snprintf(key, sizeof key, "branch.%s." SUP_MARK, branch);
    argv[0] = git_exe;
    argv[1] = "-C";
    argv[2] = (char *)cwd;
    argv[3] = "config";
    argv[4] = "--local";
    argv[5] = "--unset-all";
    argv[6] = key;
    argv[7] = NULL;
    (void)run_capture(argv, cwd, NULL, 0, 1);
}

/* True when "path" is the top of a working worktree. */
    static int
worktree_ok(const char *cwd, const char *path)
{
    char	*argv[8];
    char	out[SUP_PATH];
    char	top[SUP_PATH];
    char	want[SUP_PATH];
    char	*nl;

    argv[0] = git_exe;
    argv[1] = "-C";
    argv[2] = (char *)path;
    argv[3] = "rev-parse";
    argv[4] = "--show-toplevel";
    argv[5] = NULL;
    if (run_capture(argv, cwd, out, sizeof out, 0) != 0)
	return 0;
    nl = strpbrk(out, "\r\n");
    if (nl != NULL)
	*nl = '\0';
    path_canon(out, top, sizeof top);
    path_canon(path, want, sizeof want);
    return path_inside(top, want) && path_inside(want, top);
}

/* "<worktree>.removing" is there while a worktree is being removed, so that
 * an interrupted remove is told apart from a session that was left. */
    static void
marker_set(const char *path, int on)
{
    char	name[SUP_PATH + 16];
    FILE	*fp;

    snprintf(name, sizeof name, "%s.removing", path);
    if (!on)
	remove(name);
    else if ((fp = fopen(name, "w")) != NULL)
	fclose(fp);
}

/* Remove the sessions directory once nothing of a session is left in it.
 * Only the state of Session 1 does not count. */
    static void
tidy_sessions_dir(const char *dir)
{
    char	name[SUP_PATH + 32];
    int		others = 0;
#ifdef _WIN32
    WIN32_FIND_DATAA	fd;
    HANDLE		h;

    snprintf(name, sizeof name, "%s\\*", dir);
    h = FindFirstFileA(name, &fd);
    if (h == INVALID_HANDLE_VALUE)
	return;
    do
	if (strcmp(fd.cFileName, ".") != 0 && strcmp(fd.cFileName, "..") != 0
		&& strncmp(fd.cFileName, "session-1.state", 15) != 0)
	    ++others;
    while (FindNextFileA(h, &fd));
    FindClose(h);
#else
    DIR			*d = opendir(dir);
    struct dirent	*de;

    if (d == NULL)
	return;
    while ((de = readdir(d)) != NULL)
	if (strcmp(de->d_name, ".") != 0 && strcmp(de->d_name, "..") != 0
		&& strncmp(de->d_name, "session-1.state", 15) != 0)
	    ++others;
    closedir(d);
#endif
    if (others > 0)
	return;
    snprintf(name, sizeof name, "%s/session-1.state", dir);
    remove(name);
    snprintf(name, sizeof name, "%s/session-1.state.tmp", dir);
    remove(name);
#ifdef _WIN32
    RemoveDirectoryA(dir);
#else
    rmdir(dir);
#endif
}

    static void
job_add(sup_job_T *j)
{
    char	*argv[12];
    char	parent[SUP_PATH];
    char	base[256];
    char	dir[SUP_PATH];
    char	owner[SUP_PATH + 8];
    char	ref[SUP_NAME + 32];
    char	other[SUP_NAME];
    char	*marks;
    char	err[512];
    int		code;
    int		tries;

    j->ok = 0;
    j->err[0] = '\0';
    if (resolve_main(j->cwd, j->main_root, sizeof j->main_root, NULL, 0,
						    err, sizeof err) != 0)
    {
	snprintf(j->err, sizeof j->err, "%s", err[0] != '\0' ? err
						: "aVim: not a git repository");
	return;
    }
    snprintf(ref, sizeof ref, "refs/heads/%s", j->branch);
    argv[0] = git_exe;
    argv[1] = "-C";
    argv[2] = j->cwd;
    argv[3] = "check-ref-format";
    argv[4] = ref;
    argv[5] = NULL;
    if (run_capture(argv, j->cwd, NULL, 0, 1) != 0)
    {
	snprintf(j->err, sizeof j->err, "aVim: not a valid branch name");
	return;
    }
    /* A session makes its own branch: closing it removes the branch, which
     * must not happen to one that was there before. */
    if (branch_exists(j->cwd, j->branch))
    {
	snprintf(j->err, sizeof j->err,
		"aVim: a branch named %s already exists", j->branch);
	return;
    }
    dirname_of(j->main_root, parent, sizeof parent);
    basename_of(j->main_root, base, sizeof base);
    snprintf(dir, sizeof dir, "%s/%s.sessions", parent, base);
    marks = marks_read(j->cwd);
    /* Another aVim in the same repository may own this number: its worktree
     * or branch is there.  Take the next free one instead of failing. */
    for (tries = 0; ; ++tries)
    {
	snprintf(j->path, sizeof j->path, "%s/session-%d", dir, j->new_id);
	default_branch(ref, sizeof ref, j->new_id);
	snprintf(owner, sizeof owner, "%s.owner", j->path);
	if (!path_exists(j->path) && !path_exists(owner)
		&& !branch_exists(j->cwd, ref)
		&& !marks_find(marks, j->path, other, sizeof other))
	    break;
	if (tries >= 64 || j->new_id >= 100000)
	{
	    snprintf(j->err, sizeof j->err,
		    "aVim: no free session number in %s", dir);
	    free(marks);
	    return;
	}
	++j->new_id;
    }
    free(marks);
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
    code = run_capture(argv, j->cwd, err, sizeof err, 1);
    if (code != 0)
    {
	/* A failing hook leaves the worktree behind.  Record it, so that the
	 * next start offers it under its name. */
	if (path_exists(j->path) && branch_exists(j->cwd, j->branch))
	    (void)mark_write(j->cwd, j->branch, j->path);
	one_line(err);
	trim_end(err);
	if (err[0] == '\0')
	    snprintf(j->err, sizeof j->err,
		    "aVim: could not create %s", j->path);
	else
	    snprintf(j->err, sizeof j->err, "aVim: %s", err);
	return;
    }
    /* The session works without the record, say so and go on. */
    if (!mark_write(j->cwd, j->branch, j->path))
	snprintf(j->err, sizeof j->err,
		"aVim: could not record the name in the git config");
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
    char	owner[SUP_PATH + 8];

    j->ok = 0;
    cwd = main_root[0] != '\0' ? main_root : j->cwd;
    if (!find_git())
    {
	snprintf(j->err, sizeof j->err, "aVim: git was not found");
	return;
    }
    exists = path_exists(j->path);
    marker_set(j->path, 1);
    argv[0] = git_exe;
    argv[1] = "-C";
    argv[2] = (char *)cwd;
    argv[3] = "worktree";
    argv[4] = "remove";
    argv[5] = "--force";
    argv[6] = j->path;
    argv[7] = NULL;
    err[0] = '\0';
    if (exists && run_capture(argv, cwd, err, sizeof err, 1) != 0)
    {
	one_line(err);
	trim_end(err);
	snprintf(j->err, sizeof j->err, "aVim: could not remove %s%s%s",
		j->path, err[0] != '\0' ? ": " : "", err);
	/* Still whole, for example locked: not an interrupted remove. */
	if (worktree_ok(cwd, j->path))
	    marker_set(j->path, 0);
	return;
    }
    /* A worktree whose directory is gone still has its record. */
    argv[3] = "worktree";
    argv[4] = "prune";
    argv[5] = NULL;
    (void)run_capture(argv, cwd, NULL, 0, 1);
    argv[3] = "branch";
    argv[4] = "-D";
    argv[5] = j->branch;
    argv[6] = NULL;
    /* git refuses when the branch is checked out somewhere else.  It is kept,
     * and no longer counts as a session's. */
    j->err[0] = '\0';
    if (run_capture(argv, cwd, NULL, 0, 1) != 0)
    {
	if (branch_exists(cwd, j->branch))
	    snprintf(j->err, sizeof j->err,
		    "aVim: kept the branch %s, git could not delete it",
		    j->branch);
	mark_drop(cwd, j->branch);
    }
    snprintf(owner, sizeof owner, "%s.owner", j->path);
    remove(owner);
    snprintf(owner, sizeof owner, "%s.state", j->path);
    remove(owner);
    marker_set(j->path, 0);
    dirname_of(j->path, dir, sizeof dir);
    tidy_sessions_dir(dir);
    j->ok = 1;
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

    j->ok = 0;
    cwd = main_root[0] != '\0' ? main_root : j->cwd;
    if (!find_git())
    {
	snprintf(j->err, sizeof j->err, "aVim: git was not found");
	return;
    }
    if (path_exists(j->path))
    {
	if (!worktree_ok(cwd, j->path))
	{
	    /* The repository or the worktree was moved. */
	    argv[0] = git_exe;
	    argv[1] = "-C";
	    argv[2] = (char *)cwd;
	    argv[3] = "worktree";
	    argv[4] = "repair";
	    argv[5] = j->path;
	    argv[6] = NULL;
	    (void)run_capture(argv, cwd, NULL, 0, 1);
	}
	if (!worktree_ok(cwd, j->path))
	{
	    snprintf(j->err, sizeof j->err,
		    "aVim: %.400s is not a working worktree, it was left as it is",
		    j->path);
	    return;
	}
	if (!branch_exists(cwd, j->branch))
	    snprintf(j->err, sizeof j->err,
		    "aVim: the branch %s is gone, the files are as they were",
		    j->branch);
	j->ok = 1;
	return;
    }
    dirname_of(j->path, dir, sizeof dir);
#ifdef _WIN32
    CreateDirectoryA(dir, NULL);
#else
    mkdir(dir, 0755);
#endif
    /* The record of the old directory would make "add" refuse. */
    argv[0] = git_exe;
    argv[1] = "-C";
    argv[2] = (char *)cwd;
    argv[3] = "worktree";
    argv[4] = "prune";
    argv[5] = NULL;
    (void)run_capture(argv, cwd, NULL, 0, 1);
    argv[3] = "worktree";
    argv[4] = "add";
    argv[5] = j->path;
    argv[6] = j->branch;
    argv[7] = NULL;
    err[0] = '\0';
    if (run_capture(argv, cwd, err, sizeof err, 1) != 0)
    {
	one_line(err);
	trim_end(err);
	if (err[0] == '\0')
	    snprintf(j->err, sizeof j->err, "aVim: could not restore %s", j->path);
	else
	    snprintf(j->err, sizeof j->err, "aVim: %s", err);
	return;
    }
    snprintf(j->err, sizeof j->err,
	    "aVim: the directory of %s was gone, only commits came back",
	    j->branch);
    j->ok = 1;
}

/* True for a line of "git status" that is an untracked swap file of Vim,
 * ".name.sw?". */
    static int
is_swap_line(const char *line, const char *end)
{
    const char	*base;
    const char	*p;

    if (strncmp(line, "?? ", 3) != 0)
	return 0;
    if (end > line && end[-1] == '\r')
	--end;
    if (end > line && end[-1] == '"')
	--end;
    base = line + 3;
    for (p = base; p < end; ++p)
	if (*p == '/')
	    base = p + 1;
    if (base < end && *base == '"')
	++base;
    return end - base > 5 && *base == '.' && strncmp(end - 4, ".sw", 3) == 0
	    && end[-1] >= 'a' && end[-1] <= 'p';
}

/* Count the lines of "git status".  -1 when git fails.  With "live" the swap
 * files of the editor that runs there do not count, they go when it does.
 * Those left by an editor that was killed can hold work, they do count. */
    static long
count_changes(const char *path, int live)
{
    char	*argv[8];
    char	*out;
    char	*p;
    long	n = 0;
    size_t	cap = 256 * 1024;

    out = malloc(cap);
    if (out == NULL)
	return -1;
    argv[0] = git_exe;
    argv[1] = "-C";
    argv[2] = (char *)path;
    argv[3] = "status";
    argv[4] = "--porcelain";
    argv[5] = "--untracked-files=all";
    argv[6] = NULL;
    if (run_capture(argv, path, out, cap, 0) != 0)
	n = -1;
    else
    {
	char	*line = out;

	for (p = out; *p != '\0'; ++p)
	    if (*p == '\n')
	    {
		if (!live || !is_swap_line(line, p))
		    ++n;
		line = p + 1;
	    }
    }
    free(out);
    return n;
}

/* The commits that no branch that stays, tag or remote has: those of the
 * branch of "r", and those of what is checked out in its worktree. */
    static long
count_commits(const char *cwd, const risk_T *r)
{
    char	*argv[SUP_MAX + 16];
    char	excl[SUP_MAX][SUP_NAME + 16];
    char	head[128];
    char	out[64];
    char	*nl;
    int		n = 0, i, tips;

    head[0] = '\0';
    if (path_exists(r->path))
    {
	argv[0] = git_exe;
	argv[1] = "-C";
	argv[2] = (char *)r->path;
	argv[3] = "rev-parse";
	argv[4] = "-q";
	argv[5] = "--verify";
	argv[6] = "HEAD";
	argv[7] = NULL;
	if (run_capture(argv, r->path, head, sizeof head, 0) != 0)
	    head[0] = '\0';
	nl = strpbrk(head, "\r\n");
	if (nl != NULL)
	    *nl = '\0';
    }
    argv[n++] = git_exe;
    argv[n++] = "-C";
    argv[n++] = (char *)cwd;
    argv[n++] = "rev-list";
    argv[n++] = "--count";
    tips = n;
    if (head[0] != '\0')
	argv[n++] = head;
    if (branch_exists(cwd, r->branch))
	argv[n++] = (char *)r->branch;
    if (n == tips)
	return 0;
    argv[n++] = "--not";
    /* Every branch that could be deleted with this one does not count as a
     * place where a commit stays. */
    for (i = 0; i < risk_n; ++i)
    {
	snprintf(excl[i], sizeof excl[i], "--exclude=%s", risk[i].branch);
	argv[n++] = excl[i];
    }
    argv[n++] = "--branches";
    argv[n++] = "--remotes";
    argv[n++] = "--tags";
    argv[n] = NULL;
    if (run_capture(argv, cwd, out, sizeof out, 0) != 0)
	return -1;
    return atol(out);
}

    static void
job_inspect(void)
{
    const char	*cwd = main_root[0] != '\0' ? main_root : start_cwd;
    int		i;

    if (!find_git())
	return;
    for (i = 0; i < risk_n; ++i)
    {
	risk_T	*r = &risk[i];

	r->files = path_exists(r->path) ? count_changes(r->path, r->live) : 0;
	r->commits = count_commits(cwd, r);
    }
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
    else if (job.kind == JOB_INSPECT)
	job_inspect();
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
	else if (job.kind == JOB_INSPECT)
	    job_inspect();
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
	else if (job.kind == JOB_INSPECT)
	    job_inspect();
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
	{
	    /* It stays on disk, for this or another aVim to restore. */
	    if (done.kind == JOB_ADOPT)
		drop_owner(done.path);
	    err_to(done.req_id, done.err[0] != '\0' ? done.err
		    : done.kind == JOB_ADOPT
		    ? "aVim: could not restore the session"
		    : "aVim: could not create the session");
	}
	else
	{
	    sup_sess_T	*s;

	    if (main_root[0] == '\0')
		snprintf(main_root, sizeof main_root, "%s", done.main_root);
	    s = sup_slot();
	    if (s == NULL && done.kind == JOB_ADOPT)
	    {
		/* A restored worktree has work in it, it is never removed
		 * because it cannot be shown. */
		drop_owner(done.path);
		err_to(done.req_id, "aVim: too many sessions");
	    }
	    else if (s == NULL)
	    {
		sup_job_T	rm;

		err_to(done.req_id, "aVim: too many sessions");
		/* The worktree exists and nothing will run in it. */
		memset(&rm, 0, sizeof rm);
		rm.kind = JOB_REMOVE;
		rm.req_id = done.req_id;
		rm.new_id = done.new_id;
		snprintf(rm.path, sizeof rm.path, "%s", done.path);
		snprintf(rm.branch, sizeof rm.branch, "%s", done.branch);
		snprintf(rm.cwd, sizeof rm.cwd, "%s", done.cwd);
		enqueue_job(&rm);
	    }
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
		session_name(s->name, sizeof s->name, done.new_id,
								done.branch);
		snprintf(s->accent, sizeof s->accent, "%s", done.accent);
		snprintf(s->worktree, sizeof s->worktree, "%s", done.path);
		snprintf(s->branch, sizeof s->branch, "%s", done.branch);
		s->restored = done.kind == JOB_ADOPT;
		if (!sup_spawn(s) && done.kind == JOB_ADOPT)
		{
		    drop_owner(done.path);
		    err_to(done.req_id, "aVim: could not restore the session");
		    s->id = 0;
		}
		else if (!s->alive)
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
		    /* Created or restored, with something to say about it. */
		    if (done.err[0] != '\0')
			err_to(done.req_id, done.err);
		    if (done.kind == JOB_ADD && done.req_id == REQ_SERVE)
		    {
			char	num[16];

			/* Shown on the other device, not here. */
			snprintf(num, sizeof num, "%d", s->id);
			sup_broadcast();
			serve_put("CREATED", num);
		    }
		    else if (done.kind == JOB_ADD)
			sup_attach(s->id, 1);
		    else
		    {
			stale_drop(s->id);
			sup_broadcast();
		    }
		}
	    }
	}
    }
    else if (done.kind == JOB_REMOVE)
    {
	if (done.ok)
	    stale_drop(done.new_id);
	if (done.err[0] != '\0')
	{
	    err_to(attached_id, done.err);
	    /* Nothing is on the screen to show it once aVim is going. */
	    if (quit_state == QUIT_EXIT || stop_loop)
		report_add(done.err);
	}
    }
    else if (done.kind == JOB_INSPECT)
	inspect_done();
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
/* Compositor pid of the session on screen.  The signal handler forwards
 * SIGINT and SIGTSTP there.  The editor shares that process group, and its
 * pid is the group id, so a stop that the editor itself sent is recognized
 * and is not forwarded back. */
static volatile sig_atomic_t	sig_comp;

    static void
sup_note_comp(void)
{
    sup_sess_T	*s = sup_find(attached_id);

    sig_comp = (s != NULL && s->p.pid > 1) ? (sig_atomic_t)s->p.pid : 0;
}

/*
 * SIGINT and SIGTSTP from outside this session are for the editor.  They
 * arrive here because the test, or the shell, signals the process it
 * started.  A SIGTSTP that the editor sent (it is in the compositor's
 * group) stops this process instead: the compositor's group is orphaned
 * and the kernel would discard that stop.
 */
    static void
sup_signal(int sig, siginfo_t *si, void *ctx)
{
    char	b;
    int		saved = errno;
    pid_t	comp = (pid_t)sig_comp;
    pid_t	sender = (si != NULL) ? si->si_pid : 0;

    (void)ctx;
    if (sig == SIGINT || sig == SIGTSTP)
    {
	int	from_child = sender > 1 && comp > 1
					&& getpgid(sender) == comp;

	if (from_child)
	{
	    if (sig == SIGTSTP)
	    {
		b = 'z';
		if (sig_wr >= 0 && write(sig_wr, &b, 1) < 0)
		    ;
	    }
	}
	else if (comp > 1)
	    kill(comp, sig);
	errno = saved;
	return;
    }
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
    sa.sa_sigaction = sup_signal;
    sigemptyset(&sa.sa_mask);
    sa.sa_flags = SA_SIGINFO;
    sigaction(SIGCHLD, &sa, NULL);
    sigaction(SIGWINCH, &sa, NULL);
    sigaction(SIGTERM, &sa, NULL);
    sigaction(SIGHUP, &sa, NULL);
    sigaction(SIGINT, &sa, NULL);
    sigaction(SIGQUIT, &sa, NULL);
    sigaction(SIGTSTP, &sa, NULL);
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

    /* The main thread owns the signals.  This thread only drains. */
    sigemptyset(&set);
    sigaddset(&set, SIGCHLD);
    sigaddset(&set, SIGWINCH);
    sigaddset(&set, SIGTERM);
    sigaddset(&set, SIGHUP);
    sigaddset(&set, SIGINT);
    sigaddset(&set, SIGQUIT);
    sigaddset(&set, SIGTSTP);
    pthread_sigmask(SIG_BLOCK, &set, NULL);
    for (;;)
    {
	fd_set		rf;
	int		pr;
	ssize_t		n;
	int		maxfd = s->p.master > s->p.stop_rd
					? s->p.master : s->p.stop_rd;

	if (flag_get(&s->p.stop))
	    break;
	/* select(), not poll(): poll() does not work on a tty on macOS.  The
	 * stop pipe is written once to end the wait, so there is no window
	 * between the flag test and the wait in which the wake is lost. */
	FD_ZERO(&rf);
	FD_SET(s->p.master, &rf);
	FD_SET(s->p.stop_rd, &rf);
	pr = select(maxfd + 1, &rf, NULL, NULL, NULL);
	if (pr < 0)
	{
	    if (errno == EINTR)
		continue;
	    break;
	}
	if (FD_ISSET(s->p.stop_rd, &rf))
	    break;
	if (!FD_ISSET(s->p.master, &rf))
	    continue;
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
	if (strcmp(g_argv[i], "--avim-compositor") == 0)
	    extra = 0;
    a = malloc((size_t)(g_argc + extra + 1) * sizeof(char *));
    if (a == NULL)
	return NULL;
    for (i = 0; i < g_argc; ++i)
	a[i] = g_argv[i];
    if (extra)
	a[g_argc] = "--avim-compositor";
    a[g_argc + extra] = NULL;
    return a;
}

    static char **
build_child_env(sup_sess_T *s)
{
    extern char	**environ;
    int		n = 0, i, j;
    char	**e;
    char	*id, *name, *accent, *port, *tok, *leader, *state, *restore;
    char	path[SUP_PATH + 32];

    while (environ[n] != NULL)
	++n;
    e = malloc((size_t)(n + 9) * sizeof(char *));
    id = malloc(64);
    name = malloc(SUP_NAME + 32);
    accent = malloc(64);
    port = malloc(64);
    tok = malloc(80);
    leader = malloc(64);
    state = malloc(SUP_PATH + 64);
    restore = malloc(64);
    if (e == NULL || id == NULL || name == NULL || accent == NULL
	    || port == NULL || tok == NULL || leader == NULL
	    || state == NULL || restore == NULL)
    {
	free(e); free(id); free(name); free(accent); free(port); free(tok);
	free(leader); free(state); free(restore);
	return NULL;
    }
    state_path(s, path, sizeof path);
    snprintf(state, SUP_PATH + 64, "AVIM_SESSION_STATE=%s", path);
    snprintf(restore, 64, "AVIM_SESSION_RESTORE=%d", s->restored);
    snprintf(id, 64, "AVIM_SESSION_ID=%d", s->id);
    snprintf(name, SUP_NAME + 32, "AVIM_SESSION_NAME=%s", s->name);
    snprintf(accent, 64, "AVIM_SESSION_ACCENT=%s", s->accent);
    snprintf(port, 64, "AVIM_SESSION_PORT=%d", sup_port);
    snprintf(tok, 80, "AVIM_SESSION_TOKEN=%s", token);
    snprintf(leader, 64, "AVIM_SESSION_LEADER=%ld", (long)getpid());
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
    e[j++] = leader;
    e[j++] = state;
    e[j++] = restore;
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
	static const char	gone[] = " (deleted)";
	size_t			gl = sizeof gone - 1;

	exe_path[n] = '\0';
	/* The binary was replaced while this ran, an upgrade.  The new one
	 * is at the same path. */
	if ((size_t)n > gl && strcmp(exe_path + n - gl, gone) == 0)
	    exe_path[n - gl] = '\0';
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

    static void
spawn_undo(sup_sess_T *s)
{
    if (s->p.master >= 0)
	close(s->p.master);
    if (s->p.stop_rd >= 0)
	close(s->p.stop_rd);
    if (s->p.stop_wr >= 0)
	close(s->p.stop_wr);
    s->p.master = s->p.stop_rd = s->p.stop_wr = -1;
    free(s->ring);
    s->ring = NULL;
}

/*
 * Start the session compositor on a new pty.  The compositor starts the
 * editor.  FAIL when the pty, the thread or the exec failed, so Session 1
 * can fall back to a plain editor and a later session can be removed.
 */
    static int
sup_spawn(sup_sess_T *s)
{
    int		master = -1, slave = -1;
    int		errp[2], stopp[2];
    char	**argv, **envp;
    pid_t	pid;
    int		e = 0;
    ssize_t	r;

    s->p.master = s->p.stop_rd = s->p.stop_wr = -1;
    s->p.pid = -1;
    s->ring = malloc(SUP_RING);
    if (s->ring == NULL)
	return 0;
    if (sup_openpty(&master, &slave) != 0)
    {
	free(s->ring);
	s->ring = NULL;
	return 0;
    }
    if (make_pipe(&stopp[0], &stopp[1]) < 0)
    {
	close(master);
	close(slave);
	free(s->ring);
	s->ring = NULL;
	return 0;
    }
    if (pipe(errp) < 0)
    {
	close(master);
	close(slave);
	close(stopp[0]);
	close(stopp[1]);
	free(s->ring);
	s->ring = NULL;
	return 0;
    }
    set_cloexec(errp[0]);
    set_cloexec(errp[1]);
    s->p.master = master;
    s->p.stop_rd = stopp[0];
    s->p.stop_wr = stopp[1];
    /* select() cannot watch a descriptor past FD_SETSIZE. */
    argv = build_child_argv();
    envp = build_child_env(s);
    if (argv == NULL || envp == NULL || master >= FD_SETSIZE
	    || stopp[0] >= FD_SETSIZE)
    {
	free(argv);
	free_child_env(envp);
	close(slave);
	close(errp[0]);
	close(errp[1]);
	spawn_undo(s);
	return 0;
    }
    mu_init(s);
    flag_set(&s->p.forward, s->id == attached_id);
    flag_set(&s->p.stop, 0);
    flag_set(&s->p.eof_flag, 0);
    s->wake_posted = 0;
    s->head = s->len = 0;
    pid = fork();
    if (pid < 0)
    {
	free(argv);
	free_child_env(envp);
	close(slave);
	close(errp[0]);
	close(errp[1]);
	spawn_undo(s);
	return 0;
    }
    if (pid == 0)
    {
	(void)setsid();
	(void)ioctl(slave, TIOCSCTTY, 0);
	exec_child(s->worktree, slave, slave, slave, exe_path, argv, envp,
								errp[1]);
    }
    free(argv);
    free_child_env(envp);
    close(slave);
    close(errp[1]);
    /* The write end closes when the exec succeeds.  Anything read is the
     * errno of a chdir or exec that failed. */
    do
	r = read(errp[0], &e, sizeof e);
    while (r < 0 && errno == EINTR);
    close(errp[0]);
    if (r > 0)
    {
	while (waitpid(pid, NULL, 0) < 0 && errno == EINTR)
	    ;
	spawn_undo(s);
	return 0;
    }
    s->p.pid = pid;
    s->alive = 1;
    if (pthread_create(&s->p.thread, NULL, reader_fn, s) != 0)
    {
	kill_pid(pid, SIGKILL);
	while (waitpid(pid, NULL, 0) < 0 && errno == EINTR)
	    ;
	spawn_undo(s);
	s->alive = 0;
	s->p.pid = -1;
	return 0;
    }
    s->thread_live = 1;
    return 1;
}

    static void
stop_reader(sup_sess_T *s)
{
    if (s->thread_live)
    {
	char	b = 's';

	flag_set(&s->p.stop, 1);
	flag_set(&s->p.forward, 0);
	mu_lock(s);
	mu_broadcast(s);
	mu_unlock(s);
	/* The reader selects on this pipe, so it wakes even when it is not
	 * waiting yet.  A full pipe means a wake is already there. */
	if (s->p.stop_wr >= 0)
	    sup_write_ignore(s->p.stop_wr, &b, 1);
	pthread_join(s->p.thread, NULL);
	s->thread_live = 0;
    }
    if (s->p.master >= 0)
    {
	close(s->p.master);
	s->p.master = -1;
    }
    if (s->p.stop_rd >= 0)
    {
	close(s->p.stop_rd);
	s->p.stop_rd = -1;
    }
    if (s->p.stop_wr >= 0)
    {
	close(s->p.stop_wr);
	s->p.stop_wr = -1;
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
	/* Going through the sessions does not answer the agents. */
	if (attached_look && old->agent != AGENT_BUSY
				    && sup_now() - attached_at < SUP_GLANCE)
	    old->look = 1;
    }
    if (old != s)
    {
	attached_look = s->look;
	attached_at = sup_now();
    }
    s->look = 0;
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
    /* Quitting all of aVim: a worktree goes only when the user said so and
     * the session left on its own.  A crash or a kill keeps it. */
    if (quit_state == QUIT_EXIT)
	s->closing = s->doomed && s->left;
    else if (quit_state != QUIT_NONE && id == quit_from)
	quit_state = QUIT_NONE;
#ifndef _WIN32
    /* The editor is already reaped.  Signal its group, not the pid: the pid
     * can be recycled, and the agent and shell still share the group. */
    if (s->p.pid > 1)
    {
	kill(-s->p.pid, SIGKILL);
	s->p.pid = -1;
    }
    stop_reader(s);
#else
    /* The reader keeps draining until the pseudo console is closed: on some
     * Windows 10 builds ClosePseudoConsole() waits for its last output to be
     * read.  It drops what it reads, so it cannot block on the host. */
    flag_set(&s->p.forward, 0);
    mu_lock(s);
    mu_broadcast(s);
    mu_unlock(s);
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
    if (s->p.in_write != NULL)
    {
	CloseHandle(s->p.in_write);
	s->p.in_write = NULL;
    }
    if (s->p.conpty != NULL && pClosePseudoConsole != NULL)
    {
	pClosePseudoConsole(s->p.conpty);
	s->p.conpty = NULL;
    }
    if (s->thread_live && s->p.thread != NULL)
    {
	/* The closed console ends the read.  Cancel it if it did not. */
	if (WaitForSingleObject(s->p.thread, 2000) != WAIT_OBJECT_0)
	{
	    flag_set(&s->p.stop, 1);
	    CancelSynchronousIo(s->p.thread);
	    WaitForSingleObject(s->p.thread, 2000);
	}
	CloseHandle(s->p.thread);
	s->p.thread = NULL;
	s->thread_live = 0;
    }
    if (s->p.out_read != NULL)
    {
	CloseHandle(s->p.out_read);
	s->p.out_read = NULL;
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
    s->restored = 0;
    s->reported = s->left = s->doomed = s->running = 0;
    s->comments = 0;
    s->agent = AGENT_NONE;
    s->look = 0;
    s->added = s->deleted = s->fresh = 0;
    s->unsaved[0] = '\0';
    s->worktree[0] = '\0';
    s->accent[0] = '\0';
    s->branch[0] = '\0';
    if (quit_state == QUIT_EXIT)
	;	/* every session is leaving, none takes the screen */
    else if (attached_id == id)
	attach_other(id);
    else
	sup_broadcast();
    if (!any_alive())
	stop_loop = 1;
    /* The session that asked to run a command is gone: end the others and
     * run it. */
    if (exec_cmd[0] != '\0' && id == exec_session)
	stop_loop = 1;
}

#ifndef _WIN32
/*
 * :suspend stops the compositor's process group.  This process is the one
 * the shell started, so stop it too.  Continue the compositor after the
 * shell brings this process back.
 */
    static void
suspend_attached(sup_sess_T *s)
{
    struct sigaction	sa, oldsa;
    sigset_t		set, oldset;

    flag_set(&s->p.forward, 0);
    mu_lock(s);
    s->head = 0;
    s->len = 0;
    s->wake_posted = 0;
    mu_broadcast(s);
    mu_unlock(s);
    raw_leave();
    memset(&sa, 0, sizeof sa);
    sa.sa_handler = SIG_DFL;
    sigemptyset(&sa.sa_mask);
    sigaction(SIGTSTP, &sa, &oldsa);
    sigemptyset(&set);
    sigaddset(&set, SIGTSTP);
    sigprocmask(SIG_UNBLOCK, &set, &oldset);
    raise(SIGTSTP);
    sigprocmask(SIG_SETMASK, &oldset, NULL);
    sigaction(SIGTSTP, &oldsa, NULL);
    raw_enter();
    flag_set(&s->p.forward, 1);
    if (s->p.pid > 1)
	kill(-s->p.pid, SIGCONT);
}

    static void
consider_dead(sup_sess_T *s)
{
    int		st;
    pid_t	p;

    if (!s->alive || s->p.pid <= 0)
	return;
    p = waitpid(s->p.pid, &st, WNOHANG | WUNTRACED);
    if (p == 0)
	return;
    if (p > 0 && WIFSTOPPED(st))
    {
	if (WSTOPSIG(st) == SIGTSTP && s->id == attached_id)
	    suspend_attached(s);
	else if (s->p.pid > 1)
	    kill(-s->p.pid, SIGCONT);
	return;
    }
    /* The parent ends with what Session 1 ended with: ":cq" must still make
     * "git commit" give up when aVim is its editor. */
    if (p > 0 && s->id == 1)
    {
	if (WIFEXITED(st))
	    exit_status = WEXITSTATUS(st);
	else if (WIFSIGNALED(st))
	    exit_status = 128 + WTERMSIG(st);
    }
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
    char	owner[SUP_PATH + 8];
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
    char	owner[SUP_PATH + 8];

    if (path == NULL || path[0] == '\0')
	return;
    snprintf(owner, sizeof owner, "%s.owner", path);
    remove(owner);
}

/* Make the worktree "path" ours.  Returns 0 when another aVim that runs has
 * it.  A lock in the git directory keeps two that start together apart. */
    static int
claim_session(const char *path)
{
    char	name[SUP_PATH + 32];
    char	dir[SUP_PATH];
    int		ok = 0;
#ifdef _WIN32
    HANDLE	lock = INVALID_HANDLE_VALUE;
    int		tries;
#else
    int		lock;
    struct flock	fl;
#endif

    snprintf(name, sizeof name, "%s/avim.lock", git_common);
#ifdef _WIN32
    for (tries = 0; tries < 100; ++tries)
    {
	lock = CreateFileA(name, GENERIC_WRITE, 0, NULL, OPEN_ALWAYS,
		FILE_ATTRIBUTE_NORMAL | FILE_FLAG_DELETE_ON_CLOSE, NULL);
	if (lock != INVALID_HANDLE_VALUE)
	    break;
	Sleep(20);
    }
#else
    lock = open(name, O_CREAT | O_RDWR, 0644);
    if (lock >= 0)
    {
	set_cloexec(lock);
	memset(&fl, 0, sizeof fl);
	fl.l_type = F_WRLCK;
	fl.l_whence = SEEK_SET;
	while (fcntl(lock, F_SETLKW, &fl) < 0 && errno == EINTR)
	    ;
    }
#endif
    if (!owner_alive(path))
    {
	dirname_of(path, dir, sizeof dir);
#ifdef _WIN32
	CreateDirectoryA(dir, NULL);
#else
	mkdir(dir, 0755);
#endif
	write_owner(path);
	ok = 1;
    }
#ifdef _WIN32
    if (lock != INVALID_HANDLE_VALUE)
	CloseHandle(lock);
#else
    if (lock >= 0)
	close(lock);
#endif
    return ok;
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
    char	owner[SUP_PATH + 8];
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
	DWORD	code = 0;
	int	alive;

	if (h == NULL)
	    return 0;
	/* A handle can be opened for a process that already ended. */
	alive = GetExitCodeProcess(h, &code) && code == STILL_ACTIVE;
	CloseHandle(h);
	return alive;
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
# elif defined(__APPLE__)
    {
	char	exe[PROC_PIDPATHINFO_MAXSIZE];

	/* The pid may belong to another program by now. */
	if (proc_pidpath((int)pid, exe, sizeof exe) <= 0)
	    return 0;
	return strstr(exe, "avim") != NULL;
    }
# else
    return 1;
# endif
#endif
}

/* True when "inner" is "outer" or below it.  Separators and, where the file
 * system ignores case, letters are compared the way the system does. */
    static int
path_inside(const char *inner, const char *outer)
{
    size_t	i;

    for (i = 0; outer[i] != '\0'; ++i)
    {
	char	a = inner[i];
	char	b = outer[i];

	if (a == '\0')
	    return 0;
#if defined(_WIN32) || defined(__APPLE__)
	a = (char)tolower((unsigned char)a);
	b = (char)tolower((unsigned char)b);
#endif
	if (a == '\\')
	    a = '/';
	if (b == '\\')
	    b = '/';
	if (a != b)
	    return 0;
    }
    return inner[i] == '\0' || inner[i] == '/' || inner[i] == '\\';
}

/* The last part of "path" when it is "session-<id>" in a "*.sessions"
 * directory. */
    static int
is_session_path(const char *path, int id)
{
    char	dir[SUP_PATH];
    char	base[256];
    char	want[32];
    size_t	n;

    snprintf(want, sizeof want, "session-%d", id);
    basename_of(path, base, sizeof base);
    if (strcmp(base, want) != 0)
	return 0;
    dirname_of(path, dir, sizeof dir);
    n = strlen(dir);
    return n > 9 && strcmp(dir + n - 9, ".sessions") == 0;
}

/* The repository was moved: the record of session "id" still has the old
 * path, where there is nothing now. */
    static int
marks_find_moved(const char *marks, int id, char *branch, size_t blen)
{
    char	name[SUP_NAME];
    char	wt[SUP_PATH];
    const char	*p = marks;

    if (p == NULL)
	return 0;
    while (marks_next(&p, name, sizeof name, wt, sizeof wt))
	if (is_session_path(wt, id) && !path_exists(wt))
	{
	    snprintf(branch, blen, "%s", name);
	    return 1;
	}
    return 0;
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
    if (path_inside(start_cwd, path))
	return;
    if (owner_alive(path))
	return;
    stale[stale_n].id = id;
    stale[stale_n].pending = 1;
    snprintf(stale[stale_n].path, sizeof stale[stale_n].path, "%s", path);
    if (!marks_find(stale_marks, path, stale[stale_n].branch,
					    sizeof stale[stale_n].branch)
	    && !marks_find_moved(stale_marks, id, stale[stale_n].branch,
					    sizeof stale[stale_n].branch))
	default_branch(stale[stale_n].branch, sizeof stale[stale_n].branch, id);
    {
	char	marker[SUP_PATH + 16];

	snprintf(marker, sizeof marker, "%s.removing", path);
	stale[stale_n].partial = path_exists(marker) && path_exists(path);
    }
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
    char	common[SUP_PATH];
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
    sess_dir[0] = '\0';
    if (resolve_main(start_cwd, root, sizeof root, common, sizeof common,
						    err, sizeof err) != 0)
	return;
    if (main_root[0] == '\0')
	snprintf(main_root, sizeof main_root, "%s", root);
    dirname_of(root, parent, sizeof parent);
    basename_of(root, base, sizeof base);
    snprintf(dir, sizeof dir, "%s/%s.sessions", parent, base);
    snprintf(sess_dir, sizeof sess_dir, "%s", dir);
    snprintf(git_common, sizeof git_common, "%s", common);
    stale_marks = marks_read(start_cwd);
    scan_names(dir, dir);
    /* The branches are in the git directory shared by every worktree.  The
     * working directory may hold a ".git" file, not a directory. */
    snprintf(refs, sizeof refs, "%s/refs/heads/avim", common);
    scan_names(refs, dir);
    /* A named session whose directory is gone only has its record left. */
    if (stale_marks != NULL)
    {
	const char	*p = stale_marks;
	char		branch[SUP_NAME];
	char		wt[SUP_PATH];
	size_t		n = strlen(dir);

	while (marks_next(&p, branch, sizeof branch, wt, sizeof wt))
	    if (strncmp(wt, dir, n) == 0 && wt[n] == '/')
		stale_consider(dir, wt + n + 1);
	    else if (path_exists(wt))
	    {
		/* The repository was renamed, the worktree stayed. */
		char	other[SUP_PATH];
		char	last[256];
		size_t	len;

		dirname_of(wt, other, sizeof other);
		basename_of(wt, last, sizeof last);
		len = strlen(other);
		if (len > 9 && strcmp(other + len - 9, ".sessions") == 0)
		    stale_consider(other, last);
	    }
    }
    free(stale_marks);
    stale_marks = NULL;
    if (stale_n == 0)
	return;
    /* In the order of the numbers, not the one of the directory. */
    for (i = 1; i < stale_n; ++i)
    {
	stale_T	v = stale[i];
	int	b;

	for (b = i; b > 0 && stale[b - 1].id > v.id; --b)
	    stale[b] = stale[b - 1];
	stale[b] = v;
    }
    u += (size_t)snprintf(stale_msg + u, sizeof stale_msg - u, "STALE\n");
    for (i = 0; i < stale_n && u + SUP_NAME + 32 < sizeof stale_msg; ++i)
    {
	char	name[SUP_NAME];

	session_name(name, sizeof name, stale[i].id, stale[i].branch);
	u += (size_t)snprintf(stale_msg + u, sizeof stale_msg - u,
		"%d\t%s%s\n", stale[i].id, name,
		stale[i].partial ? " (partly removed)" : "");
    }
    if (u + 5 < sizeof stale_msg)
	snprintf(stale_msg + u, sizeof stale_msg - u, "END\n");
}

/* The session of "L" when it is Session 1 and may answer for the ones that
 * were left on disk. */
    static int
stale_asker(sup_link_T *L)
{
    if (L->idx < 0 || stale_answered)
	return 0;
    return sess[L->idx].alive && sess[L->idx].id == 1;
}

/* Claim a session that was left on disk and queue "kind" for it. */
    static void
stale_job(int i, int kind)
{
    sup_job_T	j;

    if (!claim_session(stale[i].path))
    {
	char	msg[SUP_NAME + 64];
	char	name[SUP_NAME];

	session_name(name, sizeof name, stale[i].id, stale[i].branch);
	snprintf(msg, sizeof msg, "aVim: %s is open in another aVim", name);
	stale[i].pending = 0;
	err_to(1, msg);
	return;
    }
    memset(&j, 0, sizeof j);
    j.kind = kind;
    j.req_id = 1;
    j.new_id = stale[i].id;
    if (kind == JOB_ADOPT)
	pick_accent(j.accent, sizeof j.accent);
    snprintf(j.cwd, sizeof j.cwd, "%s", start_cwd);
    snprintf(j.path, sizeof j.path, "%s", stale[i].path);
    snprintf(j.branch, sizeof j.branch, "%s", stale[i].branch);
    enqueue_job(&j);
}

    static void
cmd_restore(sup_link_T *L)
{
    int		i;

    if (!stale_asker(L))
	return;
    stale_answered = 1;
    for (i = 0; i < stale_n; ++i)
	if (stale[i].pending)
	    stale_job(i, JOB_ADOPT);
}

    static void
cmd_discard(sup_link_T *L)
{
    int		i;

    if (!stale_asker(L))
	return;
    stale_answered = 1;
    for (i = 0; i < stale_n; ++i)
	if (stale[i].pending)
	    stale_job(i, JOB_REMOVE);
}

/* Make session "name" from what is checked out in "s".  Returns why not, NULL
 * when it is being made. */
    static const char *
create_session(const sup_sess_T *s, int req_id, const char *name)
{
    sup_job_T	j;
    const char	*problem;

    problem = name_problem(name);
    if (problem != NULL)
	return problem;
    if (q_count >= SUP_MAX || (job_live && q_count >= SUP_MAX - 1))
	return "aVim: a session is already being created";
    /* Running ones and the ones being made already fill the table. */
    {
	int	n = job_live && job.kind == JOB_ADD ? 1 : 0;
	int	i;

	for (i = 0; i < SUP_MAX; ++i)
	    if (sess[i].alive)
		++n;
	for (i = 0; i < q_count; ++i)
	    if (jobq[(q_head + i) % SUP_MAX].kind == JOB_ADD)
		++n;
	if (n >= SUP_MAX)
	    return "aVim: too many sessions";
    }
    memset(&j, 0, sizeof j);
    j.kind = JOB_ADD;
    j.req_id = req_id;
    j.new_id = next_id();
    if (j.new_id > 100000)
	return "aVim: too many sessions";
    snprintf(j.cwd, sizeof j.cwd, "%s", s->worktree);
    snprintf(j.branch, sizeof j.branch, "%s", name);
    pick_accent(j.accent, sizeof j.accent);
    enqueue_job(&j);
    return NULL;
}

    static void
cmd_create(sup_link_T *L, const char *name)
{
    sup_sess_T	*s;
    const char	*problem;

    if (L->idx < 0 || L->idx >= SUP_MAX)
	return;
    s = &sess[L->idx];
    if (!s->alive)
	return;
    problem = create_session(s, s->id, name);
    if (problem != NULL)
	link_want_err(L, problem);
}

/* Tell the editor of "s" to show the Session Explorer, or remember to when it
 * has not connected yet. */
    static void
show_sessions(sup_sess_T *s)
{
    s->show_list = s->link < 0;
    if (s->link >= 0)
	link_put(&links[s->link], "SHOW", "sessions");
}

/* "ATTACH <id>", or "ATTACH <id> list" when it was chosen in the Session
 * Explorer, the session then shows its own. */
    static void
cmd_attach(sup_link_T *L, const char *arg)
{
    int		id = atoi(arg);
    sup_sess_T	*s = sup_find(id);

    if (s == NULL)
    {
	link_want_err(L, "aVim: that session is not running");
	return;
    }
    if (id != attached_id)
	sup_attach(id, 1);
    s->show_list = 0;
    if (strstr(arg, " list") != NULL)
	show_sessions(s);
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

/* "EXEC <command>": a backslash, "n" and "r" stand for a backslash, a newline
 * and a carriage return, the line has to stay one line. */
    static void
cmd_exec(sup_link_T *L, const char *arg)
{
    sup_sess_T	*s;
    size_t	u = 0;

    if (L->idx < 0)
	return;
    s = &sess[L->idx];
    if (!s->alive)
	return;
    while (*arg != '\0' && u < SUP_EXEC)
    {
	char	c = *arg++;

	if (c == '\\' && *arg != '\0')
	{
	    c = *arg++;
	    if (c == 'n')
		c = '\n';
	    else if (c == 'r')
		c = '\r';
	}
	exec_cmd[u++] = c;
    }
    exec_cmd[u] = '\0';
    exec_session = s->id;
}

/* --- quitting all of aVim ------------------------------------------------ */

/* Milliseconds since this process first asked. */
    static long
sup_now(void)
{
#ifdef _WIN32
    static DWORD	start;
    static int		set;

    if (!set)
    {
	start = GetTickCount();
	set = 1;
    }
    return (long)(GetTickCount() - start);
#else
    static time_t	start;
    struct timeval	tv;

    gettimeofday(&tv, NULL);
    if (start == 0)
	start = tv.tv_sec;
    return (long)(tv.tv_sec - start) * 1000 + tv.tv_usec / 1000;
#endif
}

    static void
report_add(const char *msg)
{
    size_t	u = strlen(exit_report);

    if (u + strlen(msg) + 3 < sizeof exit_report)
	snprintf(exit_report + u, sizeof exit_report - u, "%s\r\n", msg);
}

/* Print what has to be known once the terminal is the user's again. */
    static void
report_print(void)
{
    if (exit_report[0] != '\0')
	host_write_all(exit_report, strlen(exit_report));
}

    static void
quit_put(int id, const char *word)
{
    char	seq[32];

    snprintf(seq, sizeof seq, "%d", quit_seq);
    link_put(link_of(sup_find(id)), word, seq);
}

/* Every session with a link has answered. */
    static int
all_reported(void)
{
    int		i;

    for (i = 0; i < SUP_MAX; ++i)
	if (sess[i].alive && !sess[i].reported)
	    return 0;
    return 1;
}

    static void
quit_ask(void)
{
    int		i;

    quit_state = QUIT_ASK;
    quit_until = sup_now() + SUP_WAIT_REPORT;
    for (i = 0; i < SUP_MAX; ++i)
    {
	if (!sess[i].alive)
	    continue;
	sess[i].reported = 0;
	sess[i].comments = 0;
	sess[i].unsaved[0] = '\0';
	quit_put(sess[i].id, "PREPARE");
    }
}

    static void
risk_add(int id, const char *path, const char *branch)
{
    risk_T	*r;

    if (risk_n >= SUP_MAX)
	return;
    r = &risk[risk_n++];
    memset(r, 0, sizeof *r);
    r->id = id;
    r->files = r->commits = -1;
    snprintf(r->path, sizeof r->path, "%s", path);
    snprintf(r->branch, sizeof r->branch, "%s", branch);
    session_name(r->name, sizeof r->name, id, branch);
}

    static void
inspect_start(void)
{
    sup_job_T	j;

    memset(&j, 0, sizeof j);
    j.kind = JOB_INSPECT;
    inspecting = 1;
    enqueue_job(&j);
}

/* Fill "risk" with the running sessions, in the order of their numbers, and
 * have git look at them.  Session 1 is never deleted, it is listed for what
 * it has not written. */
    static void
quit_inspect(int state)
{
    int		i, a;

    if (inspecting)
	return;		/* quit_tick() tries again */
    quit_state = state;
    risk_n = 0;
    for (i = 0; i < SUP_MAX; ++i)
    {
	sup_sess_T	*s = &sess[i];

	if (!s->alive)
	    continue;
	risk_add(s->id, s->worktree, s->branch);
	risk[risk_n - 1].live = 1;
	risk[risk_n - 1].running = s->running;
	risk[risk_n - 1].comments = s->comments;
	risk[risk_n - 1].noreply = !s->reported;
	snprintf(risk[risk_n - 1].unsaved, SUP_UNSAVED, "%s", s->unsaved);
    }
    for (a = 1; a < risk_n; ++a)
    {
	risk_T	v = risk[a];

	for (i = a; i > 0 && risk[i - 1].id > v.id; --i)
	    risk[i] = risk[i - 1];
	risk[i] = v;
    }
    inspect_start();
}

/* One row for each entry of "risk": id, name, files, commits, whether the
 * agent runs and how many comments it did not get (in one field), whether it
 * did not answer, then the unsaved names. */
    static void
info_build(const char *head)
{
    size_t	u;
    int		i;

    u = (size_t)snprintf(info_msg, sizeof info_msg, "%s\n", head);
    for (i = 0; i < risk_n; ++i)
    {
	risk_T	*r = &risk[i];
	int	w;

	/* Room for "END" stays. */
	w = snprintf(info_msg + u, sizeof info_msg - 8 - u,
		"%d\t%s\t%ld\t%ld\t%d %d\t%d%s%s\n", r->id, r->name,
		r->id > 1 ? r->files : 0, r->id > 1 ? r->commits : 0,
		r->running, r->comments, r->noreply,
		r->unsaved[0] != '\0' ? "\t" : "", r->unsaved);
	if (w < 0 || (size_t)w >= sizeof info_msg - 8 - u)
	{
	    info_msg[u] = '\0';
	    break;
	}
	u += (size_t)w;
    }
    snprintf(info_msg + u, sizeof info_msg - u, "END\n");
}

/* Whether a delete would now lose something the dialog did not show. */
    static int
risk_grew(void)
{
    int		i, k;

    for (i = 0; i < risk_n; ++i)
    {
	if (risk[i].id <= 1)
	    continue;
	for (k = 0; k < shown_n; ++k)
	    if (shown[k].id == risk[i].id)
		break;
	if (k == shown_n || risk[i].files > shown[k].files
		|| risk[i].commits > shown[k].commits
		|| (risk[i].files < 0 && shown[k].files >= 0)
		|| (risk[i].commits < 0 && shown[k].commits >= 0))
	    return 1;
    }
    return 0;
}

    static void
quit_show(int changed)
{
    char	head[64];
    int		i;

    for (i = 0; i < risk_n; ++i)
    {
	shown[i].id = risk[i].id;
	shown[i].files = risk[i].files;
	shown[i].commits = risk[i].commits;
    }
    shown_n = risk_n;
    snprintf(head, sizeof head, "QUITINFO %d %d", quit_seq, changed);
    info_build(head);
    quit_state = QUIT_SHOWN;
    /* A session made in the meantime may have taken the screen. */
    if (attached_id != quit_from)
	sup_attach(quit_from, 1);
    link_want_info(link_of(sup_find(quit_from)));
}

/* Tell every session to leave.  "doomed" is set for those whose worktree the
 * user agreed to delete. */
    static void
quit_exit(void)
{
    int		i, k;
    char	names[SUP_REPORT / 2];
    size_t	u = 0;
    int		kept = 0;

    quit_state = QUIT_EXIT;
    quit_until = sup_now() + SUP_WAIT_EXIT;
    names[0] = '\0';
    for (i = 0; i < SUP_MAX; ++i)
    {
	sup_sess_T	*s = &sess[i];

	if (!s->alive)
	    continue;
	s->left = 0;
	s->doomed = 0;
	if (quit_delete && s->id > 1)
	    for (k = 0; k < risk_n; ++k)
		if (risk[k].id == s->id && !risk[k].noreply)
		    s->doomed = 1;
	if (s->id > 1 && !s->doomed)
	{
	    ++kept;
	    if (u + strlen(s->name) + 3 < sizeof names)
		u += (size_t)snprintf(names + u, sizeof names - u, "%s%s",
					u > 0 ? ", " : "", s->name);
	}
    }
    if (kept > 0)
    {
	char	msg[SUP_REPORT];

	snprintf(msg, sizeof msg, "aVim: kept the worktree of %s.  "
		    "Start aVim in this repository to restore.", names);
	report_add(msg);
    }
    /* Session 1 has nothing to restore next to. */
    if (quit_delete && kept == 0 && sess_dir[0] != '\0')
    {
	char	name[SUP_PATH + 32];

	snprintf(name, sizeof name, "%s/session-1.state", sess_dir);
	remove(name);
    }
    for (i = 0; i < SUP_MAX; ++i)
	if (sess[i].alive)
	    quit_put(sess[i].id, "EXIT");
}

/* A session that does not leave is stopped.  It keeps its worktree. */
    static void
quit_kill(void)
{
    int		i;

    for (i = 0; i < SUP_MAX; ++i)
    {
	if (!sess[i].alive)
	    continue;
	if (sess[i].id > 1 && sess[i].doomed)
	{
	    char	msg[SUP_NAME + 96];

	    snprintf(msg, sizeof msg,
		    "aVim: %s did not quit, its worktree was kept",
		    sess[i].name);
	    report_add(msg);
	}
	sess[i].doomed = 0;
	sess[i].left = 0;
#ifdef _WIN32
	if (sess[i].p.proc != NULL)
	    TerminateProcess(sess[i].p.proc, 1);
#else
	if (sess[i].p.pid > 0)
	    kill_pid(sess[i].p.pid, SIGKILL);
#endif
    }
}

/* Move the quit on.  Called on every turn of the main loop. */
    static void
quit_tick(void)
{
    int		busy = job_live || q_count > 0;
    int		late = sup_now() >= quit_until;
    int		i, linked = 1;

    switch (quit_state)
    {
	case QUIT_WAIT:
	    for (i = 0; i < SUP_MAX; ++i)
		if (sess[i].alive && sess[i].link < 0)
		    linked = 0;
	    if ((!busy && linked) || late)
		quit_ask();
	    break;
	case QUIT_ASK:
	    if (all_reported() || late)
		quit_inspect(QUIT_INSPECT);
	    break;
	case QUIT_SAVE:
	    if (all_reported())
	    {
		quit_put(quit_from, "QUITSAVED");
		quit_state = QUIT_SHOWN;
	    }
	    else if (late)
	    {
		link_put(link_of(sup_find(quit_from)), "QUITFAIL",
			"a session did not answer");
		quit_state = QUIT_NONE;
	    }
	    break;
	case QUIT_EXIT:
	    if (late)
	    {
		quit_kill();
		quit_until = sup_now() + SUP_WAIT_EXIT;
	    }
	    break;
    }
}

/* How long the main loop may sleep, in milliseconds, -1 for no limit. */
    static int
quit_timeout(void)
{
    return quit_state == QUIT_NONE || quit_state == QUIT_SHOWN
	    || quit_state == QUIT_INSPECT || quit_state == QUIT_CHECK ? -1 : 50;
}

    static void
inspect_done(void)
{
    inspecting = 0;
    if (quit_state == QUIT_INSPECT)
	quit_show(0);
    else if (quit_state == QUIT_CHECK)
    {
	/* A session that started while the dialog was up has not answered. */
	if (risk_grew())
	    quit_show(1);
	else
	    quit_exit();
    }
    else if (stale_asked)
    {
	sup_sess_T	*s = sup_find(1);

	info_build("STALEINFO");
	link_want_info(link_of(s));
    }
    stale_asked = 0;
}

/* "STALEINFO": what deleting the sessions on disk would lose. */
    static void
cmd_staleinfo(sup_link_T *L)
{
    int		i;

    if (!stale_asker(L) || inspecting || quit_state != QUIT_NONE)
	return;
    risk_n = 0;
    for (i = 0; i < stale_n; ++i)
	if (stale[i].pending)
	    risk_add(stale[i].id, stale[i].path, stale[i].branch);
    stale_asked = 1;
    inspect_start();
}

/* The lines of a quit: "QUIT", then, with the number of this quit,
 * "REPORT", "QUITSAVE", "SAVED", "QUITGO", "QUITCANCEL".  "BYE" is the last
 * a session says. */
    static int
cmd_quit(sup_link_T *L, char *line)
{
    sup_sess_T	*s;
    char	*arg = strchr(line, ' ');
    int		seq, i;

    if (L->idx < 0 || !sess[L->idx].alive)
	return 0;
    s = &sess[L->idx];
    seq = arg == NULL ? 0 : atoi(arg + 1);
    if (arg != NULL)
	arg = strchr(arg + 1, ' ');

    if (strcmp(line, "BYE") == 0)
	s->left = 1;
    else if (strcmp(line, "QUIT") == 0)
    {
	if (quit_state == QUIT_EXIT)
	    return 1;
	quit_from = s->id;
	++quit_seq;
	quit_state = QUIT_WAIT;
	quit_until = sup_now() + SUP_WAIT_JOBS;
    }
    else if (strncmp(line, "REPORT ", 7) == 0)
    {
	if (seq == quit_seq && arg != NULL)
	{
	    char	*names = strchr(arg + 1, '\t');

	    s->running = s->comments = 0;
	    sscanf(arg + 1, "%d %d", &s->running, &s->comments);
	    snprintf(s->unsaved, sizeof s->unsaved, "%s",
					names != NULL ? names + 1 : "");
	    s->reported = 1;
	}
    }
    else if (strncmp(line, "SAVED ", 6) == 0)
    {
	if (seq == quit_seq && quit_state == QUIT_SAVE && arg != NULL)
	{
	    if (atoi(arg + 1) != 0)
	    {
		s->unsaved[0] = '\0';
		s->reported = 1;
	    }
	    else
	    {
		char	msg[400];
		char	*why = strchr(arg + 1, ' ');

		snprintf(msg, sizeof msg, "%s: %.200s", s->name,
				why != NULL ? why + 1 : "could not be saved");
		link_put(link_of(sup_find(quit_from)), "QUITFAIL", msg);
		quit_state = QUIT_NONE;
	    }
	}
    }
    else if (strncmp(line, "QUITSAVE ", 9) == 0)
    {
	if (seq == quit_seq && s->id == quit_from && quit_state == QUIT_SHOWN)
	{
	    quit_state = QUIT_SAVE;
	    quit_until = sup_now() + SUP_WAIT_SAVE;
	    for (i = 0; i < SUP_MAX; ++i)
	    {
		if (!sess[i].alive)
		    continue;
		if (sess[i].id != quit_from && sess[i].unsaved[0] != '\0')
		{
		    sess[i].reported = 0;
		    quit_put(sess[i].id, "SAVE");
		}
		else
		    sess[i].reported = 1;
	    }
	}
    }
    else if (strncmp(line, "QUITGO ", 7) == 0)
    {
	if (seq == quit_seq && s->id == quit_from && quit_state == QUIT_SHOWN
							&& arg != NULL)
	{
	    quit_delete = strcmp(arg + 1, "delete") == 0;
	    if (quit_delete)
		quit_inspect(QUIT_CHECK);
	    else
		quit_exit();
	}
    }
    else if (strncmp(line, "QUITCANCEL ", 11) == 0)
    {
	if (seq == quit_seq && s->id == quit_from && quit_state != QUIT_EXIT)
	    quit_state = QUIT_NONE;
    }
    else
	return 0;
    return 1;
}

/* The session that somebody looks at, here or on the other device. */
    static int
seen_id(void)
{
    return serve_state == SERVE_UP ? serve_view : attached_id;
}

/* "STATUS <agent> <added> <deleted> <files not tracked>": what the Session
 * Explorer shows for this session.  Sent when it changed. */
    static void
cmd_status(sup_link_T *L, const char *arg)
{
    sup_sess_T	*s = &sess[L->idx];
    int		agent;
    long	added, deleted, fresh;

    if (!s->alive || sscanf(arg, "%d %ld %ld %ld", &agent, &added, &deleted,
								&fresh) != 4)
	return;
    if (agent < AGENT_NONE || agent > AGENT_BUSY)
	return;
    if (agent == AGENT_BUSY && s->agent != AGENT_BUSY)
	s->look = 0;
    else if (agent != AGENT_BUSY && s->agent == AGENT_BUSY && s->id != seen_id())
	s->look = 1;
    s->agent = agent;
    s->added = added;
    s->deleted = deleted;
    s->fresh = fresh;
    sup_broadcast();
}

/* "ATTENTION": the agent rang the bell. */
    static void
cmd_attention(sup_link_T *L)
{
    sup_sess_T	*s = &sess[L->idx];

    if (!s->alive || s->look || s->id == seen_id())
	return;
    s->look = 1;
    sup_broadcast();
}

/* --- another device ----------------------------------------------------- */

static int	serve_percent;
static char	serve_text[256];	/* what it does, or why it failed */
static char	serve_url[160];
static char	serve_qr[512];
static char	serve_relay[80];	/* where the helpers connect to */
static int	serve_devices;

/* What an editor has to know, in "serve_msg".  The last line is the state. */
    static void
serve_build(void)
{
    size_t	u = 0;

#define ADD(...) \
    do { \
	int w = snprintf(serve_msg + u, sizeof serve_msg - u, __VA_ARGS__); \
	if (w > 0 && (size_t)w < sizeof serve_msg - u) \
	    u += (size_t)w; \
	serve_msg[u] = '\0'; \
    } while (0)
    serve_msg[0] = '\0';
    if (serve_state == SERVE_START || serve_state == SERVE_UP)
    {
	if (serve_relay[0] != '\0')
	    ADD("SERVER relay %s\n", serve_relay);
	if (serve_url[0] != '\0')
	    ADD("SERVER url %s\n", serve_url);
	if (serve_qr[0] != '\0')
	    ADD("SERVER qr %s\n", serve_qr);
    }
    if (serve_state == SERVE_START)
	ADD("SERVER progress %d %s\n", serve_percent, serve_text);
    else if (serve_state == SERVE_UP)
	ADD("SERVER up %d\n", serve_devices);
    else if (serve_state == SERVE_FAILED)
	ADD("SERVER fail %s\n", serve_text);
    else
	ADD("SERVER off\n");
#undef ADD
}

    static void
serve_tell(sup_link_T *L)
{
    L->need_serve = 1;
    if (L->out != NULL && L->out_len == 0 && L->err_len == 0)
	link_try_send(L);
}

    static void
serve_tell_all(void)
{
    int		i;

    for (i = 0; i < SUP_LINK; ++i)
	if (links[i].used && links[i].idx >= 0)
	    serve_tell(&links[i]);
}

#ifndef _WIN32
static int	serve_fd = -1;
static pid_t	serve_pid;
static char	serve_in[SUP_LINE];
static size_t	serve_in_len;
static char	*serve_out;		/* what it did not take yet */
static size_t	serve_out_len;
static size_t	serve_out_size;

    static void
serve_add(const char *s, size_t n)
{
    if (serve_out_len + n > serve_out_size)
    {
	size_t	size = (serve_out_len + n) * 2;
	char	*grown = realloc(serve_out, size);

	if (grown == NULL)
	    return;
	serve_out = grown;
	serve_out_size = size;
    }
    memcpy(serve_out + serve_out_len, s, n);
    serve_out_len += n;
}

/* Say something to the server, when there is one. */
    static void
serve_put(const char *word, const char *msg)
{
    char	line[600];

    if (serve_fd < 0)
	return;
    snprintf(line, sizeof line - 1, "%s %s", word, msg);
    one_line(line);
    strcat(line, "\n");
    serve_add(line, strlen(line));
}

    static void
serve_close(void)
{
    if (serve_fd >= 0)
	close(serve_fd);
    serve_fd = -1;
    serve_in_len = serve_out_len = 0;
    serve_view = serve_devices = 0;
    serve_relay[0] = serve_url[0] = serve_qr[0] = '\0';
}

    static void
serve_fail(const char *why)
{
    if (serve_state == SERVE_OFF || serve_state == SERVE_FAILED)
	return;
    serve_close();
    snprintf(serve_text, sizeof serve_text, "%s", why);
    serve_state = SERVE_FAILED;
    serve_tell_all();
}

/* "SERVE <port> <directory>": start the server.  The directory has the files
 * of its page.  Port 0 leaves the choice to the server. */
    static void
serve_start(const char *arg)
{
    extern char	**environ;
    static char	dir[SUP_PATH + 32], port[32];
    char	flag[] = "--avim-server";
    char	*argv[3];
    char	**envp;
    const char	*path = strchr(arg, ' ');
    int		sv[2] = {-1, -1}, null, n = 0, i;
    pid_t	pid = -1;

    if (serve_state == SERVE_START || serve_state == SERVE_UP || path == NULL
						|| quit_state != QUIT_NONE)
	return;
    serve_close();
    /* The one before this may still say goodbye. */
    if (serve_pid > 0)
    {
	kill(serve_pid, SIGKILL);
	while (waitpid(serve_pid, NULL, 0) < 0 && errno == EINTR)
	    ;
	serve_pid = 0;
    }
    serve_state = SERVE_START;
    serve_percent = 10;
    snprintf(serve_text, sizeof serve_text, "Starting the server");
    serve_tell_all();

    while (environ[n] != NULL)
	++n;
    envp = malloc((size_t)(n + 3) * sizeof(char *));
    null = open("/dev/null", O_RDWR);
    if (envp != NULL && null >= 0
			    && socketpair(AF_UNIX, SOCK_STREAM, 0, sv) == 0)
    {
	snprintf(port, sizeof port, "AVIM_SERVER_PORT=%d", atoi(arg));
	snprintf(dir, sizeof dir, "AVIM_SERVER_DIR=%s", path + 1);
	for (i = 0; i < n; ++i)
	    envp[i] = environ[i];
	envp[n] = port;
	envp[n + 1] = dir;
	envp[n + 2] = NULL;
	argv[0] = exe_path;
	argv[1] = flag;
	argv[2] = NULL;
	pid = fork();
	if (pid == 0)
	{
	    (void)setsid();
	    exec_child(NULL, sv[1], null, null, exe_path, argv, envp, -1);
	}
    }
    free(envp);
    if (null >= 0)
	close(null);
    if (sv[1] >= 0)
	close(sv[1]);
    if (pid <= 0 || sv[0] >= FD_SETSIZE)
    {
	if (sv[0] >= 0)
	    close(sv[0]);
	serve_fail("The server could not be started.");
	return;
    }
    serve_pid = pid;
    serve_fd = sv[0];
    set_cloexec(serve_fd);
    set_nonblock(serve_fd);
    serve_table = 1;
}

/* Back to the panels of this computer. */
    static void
serve_stop(void)
{
    sup_sess_T	*s = sup_find(attached_id);

    if (serve_state == SERVE_OFF)
	return;
    /* It says goodbye to the devices when this is closed. */
    serve_close();
    serve_state = SERVE_OFF;
    serve_tell_all();
    /* This one is looked at again. */
    if (s != NULL)
	s->look = 0;
    sup_broadcast();
}

    static void
serve_reap(void)
{
    /* That its socket is closed tells the rest. */
    if (serve_pid > 0 && waitpid(serve_pid, NULL, WNOHANG) == serve_pid)
	serve_pid = 0;
}

/* A request of the other device. */
    static void
serve_line(char *line)
{
    char	*arg = strchr(line, ' ');
    sup_sess_T	*s;
    int		id;

    arg = arg != NULL ? arg + 1 : line + strlen(line);
    id = atoi(arg);
    if (strncmp(line, "PROGRESS ", 9) == 0)
    {
	char	*text = strchr(arg, ' ');

	serve_percent = id;
	snprintf(serve_text, sizeof serve_text, "%s",
					    text != NULL ? text + 1 : "");
    }
    else if (strncmp(line, "RELAY ", 6) == 0)
	snprintf(serve_relay, sizeof serve_relay, "%s", arg);
    else if (strncmp(line, "URL ", 4) == 0)
    {
	snprintf(serve_url, sizeof serve_url, "%s", arg);
	return;			/* the code comes next */
    }
    else if (strncmp(line, "QR ", 3) == 0)
	snprintf(serve_qr, sizeof serve_qr, "%s", arg);
    else if (strcmp(line, "UP") == 0)
	serve_state = SERVE_UP;
    else if (strncmp(line, "DEVICES ", 8) == 0)
	serve_devices = id;
    else if (strncmp(line, "FAIL ", 5) == 0)
    {
	serve_fail(arg);
	return;
    }
    else
    {
	s = sup_find(id);
	arg = strchr(arg, ' ');
	if (strncmp(line, "VIEW ", 5) == 0)
	{
	    serve_view = id;
	    if (s != NULL && s->look)
	    {
		s->look = 0;
		sup_broadcast();
	    }
	}
	else if (s == NULL)
	    serve_put("ERR", "That session is not running.");
	else if (strncmp(line, "CREATE ", 7) == 0 && arg != NULL)
	{
	    const char	*problem = quit_state != QUIT_NONE ? "aVim is quitting."
				    : create_session(s, REQ_SERVE, arg + 1);

	    if (problem != NULL)
		serve_put("ERR", problem);
	}
	else if (strncmp(line, "CLOSE ", 6) == 0)
	{
	    /* The editor of that session does it, as when it is asked there. */
	    if (id <= 1)
		serve_put("ERR", "Session 1 stays open.");
	    else if (link_of(s) == NULL)
		serve_closing[s - sess] = id;
	    else
		link_put(link_of(s), "REMOTECLOSE", "1");
	}
	else if (link_of(s) == NULL)
	    serve_put("ERR", "That session is still starting.");
	else if (strncmp(line, "AGENT ", 6) == 0 && arg != NULL)
	    link_put(link_of(s), "REMOTEAGENT", arg + 1);
	return;
    }
    serve_tell_all();
}

/* Read and write what there is.  Called on every turn of the main loop. */
    static void
serve_turn(const fd_set *rf)
{
    if (serve_fd >= 0 && rf != NULL && FD_ISSET(serve_fd, rf))
    {
	for (;;)
	{
	    ssize_t	n;
	    char	*nl;

	    n = recv(serve_fd, serve_in + serve_in_len,
				    sizeof serve_in - 1 - serve_in_len, 0);
	    if (n < 0 && errno == EINTR)
		continue;
	    if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK))
		break;
	    if (n <= 0)
	    {
		serve_fail("The server stopped.");
		return;
	    }
	    serve_in_len += (size_t)n;
	    serve_in[serve_in_len] = '\0';
	    while (serve_fd >= 0
			    && (nl = strchr(serve_in, '\n')) != NULL)
	    {
		char	line[1024];
		size_t	used = (size_t)(nl + 1 - serve_in);

		*nl = '\0';
		snprintf(line, sizeof line, "%s", serve_in);
		memmove(serve_in, serve_in + used, serve_in_len - used + 1);
		serve_in_len -= used;
		serve_line(line);
	    }
	    if (serve_fd < 0)
		return;
	}
    }
    if (serve_fd < 0)
	return;
    if (serve_table && serve_out_len == 0 && table_buf != NULL)
    {
	serve_table = 0;
	build_table();
	serve_add(table_buf, strlen(table_buf));
    }
    while (serve_out_len > 0)
    {
	ssize_t	n = send(serve_fd, serve_out, serve_out_len, MSG_NOSIGNAL);

	if (n < 0 && errno == EINTR)
	    continue;
	if (n <= 0)
	    break;		/* when it is gone, reading tells */
	serve_out_len -= (size_t)n;
	memmove(serve_out, serve_out + n, serve_out_len);
    }
}

#else

    static void
serve_put(const char *word, const char *msg)
{
    (void)word;
    (void)msg;
}

    static void
serve_start(const char *arg)
{
    (void)arg;
    snprintf(serve_text, sizeof serve_text, "%s",
				"This does not work on MS-Windows yet.");
    serve_state = SERVE_FAILED;
    serve_tell_all();
}

    static void
serve_stop(void)
{
    serve_state = SERVE_OFF;
    serve_tell_all();
}
#endif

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
	if (s->show_list)
	    show_sessions(s);
	if (serve_state != SERVE_OFF)
	    serve_tell(L);
	if (serve_closing[L->idx] == s->id)
	    link_put(L, "REMOTECLOSE", "1");
	serve_closing[L->idx] = 0;
	return;
    }
    if (strncmp(line, "SERVE ", 6) == 0)
    {
	serve_start(line + 6);
	return;
    }
    if (strncmp(line, "REMOTEERR ", 10) == 0)
    {
	serve_put("ERR", line + 10);
	return;
    }
    if (strcmp(line, "UNSERVE") == 0)
    {
	serve_stop();
	return;
    }
    /* The other device has the control. */
    if ((serve_state == SERVE_START || serve_state == SERVE_UP)
	    && (strncmp(line, "CREATE ", 7) == 0
		|| strncmp(line, "ATTACH ", 7) == 0))
	return;
    if (cmd_quit(L, line))
	return;
    if (strncmp(line, "CREATE ", 7) == 0)
    {
	if (quit_state == QUIT_NONE)
	    cmd_create(L, line + 7);
	else
	    link_want_err(L, "aVim: quitting, no new session now");
    }
    else if (strncmp(line, "ATTACH ", 7) == 0)
	cmd_attach(L, line + 7);
    else if (strcmp(line, "CLOSE") == 0)
	cmd_close(L);
    else if (strcmp(line, "RESTORE") == 0)
	cmd_restore(L);
    else if (strcmp(line, "DISCARD") == 0)
	cmd_discard(L);
    else if (strcmp(line, "STALEINFO") == 0)
	cmd_staleinfo(L);
    else if (strncmp(line, "STATUS ", 7) == 0)
	cmd_status(L, line + 7);
    else if (strcmp(line, "ATTENTION") == 0)
	cmd_attention(L);
    else if (strcmp(line, "SYNC") == 0)
	link_want_table(L);
    else if (strncmp(line, "EXEC ", 5) == 0)
	cmd_exec(L, line + 5);
}

    static sup_link_T *
link_new(sup_fd_T fd)
{
    int		i;
    int		one = 1;

#ifndef _WIN32
    if (fd >= FD_SETSIZE)	// select() cannot watch it
    {
	fd_close(fd);
	return NULL;
    }
#endif
    for (i = 0; i < SUP_LINK; ++i)
	if (!links[i].used)
	    break;
    if (i == SUP_LINK)
    {
	/* Every slot is taken.  A link that never said HELLO is not a
	 * session: drop one of those so a stray connection cannot keep a
	 * real one out. */
	for (i = 0; i < SUP_LINK; ++i)
	    if (links[i].used && links[i].idx < 0)
		break;
	if (i == SUP_LINK)
	{
	    fd_close(fd);
	    return NULL;
	}
	link_close(&links[i]);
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
    if (sock_event != NULL)
	WSAEventSelect(fd, (WSAEVENT)sock_event, FD_READ | FD_WRITE | FD_CLOSE);
#else
    setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, sizeof one);
# ifdef SO_NOSIGPIPE
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof one);
# endif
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
    sync_feed(c);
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
sync_out(char c)
{
    if (out_len < sizeof outbuf)
	outbuf[out_len++] = c;
}

    static void
sync_push_hold(void)
{
    size_t  i;

    for (i = 0; i < sync_len; ++i)
    {
	if (out_len == sizeof outbuf)
	{
	    flush_output();
	    if (out_len == sizeof outbuf)
		break;
	}
	sync_out(sync_hold[i]);
    }
    if (i > 0 && i < sync_len)
	memmove(sync_hold, sync_hold + i, sync_len - i);
    sync_len -= i;
}

    static void
sync_finish(void)
{
    sync_push_hold();
    if (sync_len == 0)
	sync_on = 0;
}

    static int
sync_is_prefix(const char *seq)
{
    size_t  n = strlen(seq);

    return sync_pref_len > 0 && sync_pref_len <= n
	&& memcmp(sync_pref, seq, sync_pref_len) == 0;
}

    static void
sync_stamp(void)
{
#ifdef _WIN32
    sync_tick = GetTickCount();
#else
    gettimeofday(&sync_tv, NULL);
#endif
}

    static void
sync_feed(char c)
{
    static const char	begin[] = "\033[?2026h";
    static const char	end[] = "\033[?2026l";
    const char		*want = sync_on ? end : begin;

    if (sync_pref_len < sizeof sync_pref)
	sync_pref[sync_pref_len++] = c;
    if (sync_is_prefix(want))
    {
	if (sync_pref_len == strlen(want))
	{
	    size_t  i;

	    if (!sync_on)
	    {
		sync_on = 1;
		sync_stamp();
	    }
	    for (i = 0; i < sync_pref_len; ++i)
	    {
		if (sync_len == sizeof sync_hold)
		    sync_finish();
		if (sync_len < sizeof sync_hold)
		    sync_hold[sync_len++] = sync_pref[i];
	    }
	    sync_pref_len = 0;
	    if (sync_on && c == 'l')
		sync_finish();
	    else if (sync_len == sizeof sync_hold)
		sync_finish();
	}
	return;
    }
    /* The held prefix is not this marker.  A single byte is ordinary output.
     * A longer prefix can still end with the start of the marker. */
    {
	char	replay[8];
	size_t	n = sync_pref_len;
	size_t	i;

	memcpy(replay, sync_pref, n);
	sync_pref_len = 0;
	if (n == 1)
	{
	    if (sync_on)
	    {
		if (sync_len < sizeof sync_hold)
		    sync_hold[sync_len++] = replay[0];
	    }
	    else
		sync_out(replay[0]);
	    return;
	}
	for (i = 0; i + 1 < n; ++i)
	{
	    if (sync_on)
	    {
		if (sync_len == sizeof sync_hold)
		    sync_finish();
		if (sync_len < sizeof sync_hold)
		    sync_hold[sync_len++] = replay[i];
	    }
	    else
		sync_out(replay[i]);
	}
	sync_feed(replay[n - 1]);
    }
}

    static void
sync_timeout(void)
{
    int	late = 0;

    if (!sync_on)
	return;
#ifdef _WIN32
    late = GetTickCount() - sync_tick >= 200;
#else
    {
	struct timeval	now;

	gettimeofday(&now, NULL);
	late = (long)(now.tv_sec - sync_tv.tv_sec) * 1000
	    + (now.tv_usec - sync_tv.tv_usec) / 1000 >= 200;
    }
#endif
    if (!late)
	return;
    /* A missing end marker must not freeze the host.  Show what arrived. */
    if (sync_pref_len > 0)
    {
	size_t	i;

	for (i = 0; i < sync_pref_len && sync_len < sizeof sync_hold; ++i)
	    sync_hold[sync_len++] = sync_pref[i];
	sync_pref_len = 0;
    }
    sync_finish();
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
	    /* The editor's side is gone.  Keys for it are dropped, or the
	     * loop would see a writable pty forever. */
	    in_len = 0;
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
	    if (errno != EAGAIN && errno != EWOULDBLOCK)
		stop_loop = 1;	// the terminal went away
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
	{
	    struct timeval	tv;

	    tv.tv_sec = 0;
	    tv.tv_usec = 10000;
	    select(0, NULL, NULL, NULL, &tv);
	}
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
    sigaction(SIGTSTP, &sa, NULL);
    signal(SIGPIPE, SIG_DFL);
}

    static void
suspend_self(void)
{
    struct sigaction	sa, oldsa;
    sigset_t		set, oldset;
    sup_sess_T		*s = sup_find(attached_id);

    /* This process is the one the shell is waiting on.  Its group is not
     * orphaned, so SIGTSTP stops it.  The compositor's group is orphaned and
     * the kernel would discard the same signal there. */
    if (s != NULL)
    {
	flag_set(&s->p.forward, 0);
	mu_lock(s);
	s->head = 0;
	s->len = 0;
	s->wake_posted = 0;
	mu_broadcast(s);
	mu_unlock(s);
    }
    raw_leave();
    memset(&sa, 0, sizeof sa);
    sa.sa_handler = SIG_DFL;
    sigemptyset(&sa.sa_mask);
    sigaction(SIGTSTP, &sa, &oldsa);
    sigemptyset(&set);
    sigaddset(&set, SIGTSTP);
    sigprocmask(SIG_UNBLOCK, &set, &oldset);
    raise(SIGTSTP);
    sigprocmask(SIG_SETMASK, &oldset, NULL);
    sigaction(SIGTSTP, &oldsa, NULL);
    if (s != NULL)
	flag_set(&s->p.forward, 1);
    raw_enter();
}

/*
 * Run exec_cmd with the shell in place of this process.  The terminal is the
 * user's again.  Only returns when /bin/sh cannot be run.
 */
    static void
exec_command(void)
{
    sigset_t		set;
    struct sigaction	dfl;
    int			sigs[] = {SIGCHLD, SIGWINCH, SIGTERM, SIGHUP, SIGINT,
								SIGQUIT, SIGPIPE};
    size_t		i;
    int			fd;

    memset(&dfl, 0, sizeof dfl);
    dfl.sa_handler = SIG_DFL;
    sigemptyset(&dfl.sa_mask);
    for (i = 0; i < sizeof sigs / sizeof sigs[0]; ++i)
	sigaction(sigs[i], &dfl, NULL);
    sigemptyset(&set);
    sigprocmask(SIG_SETMASK, &set, NULL);
    for (fd = 3; fd < close_lim; ++fd)
	close(fd);
    execl("/bin/sh", "sh", "-c", exec_cmd, (char *)NULL);
    fprintf(stderr, "aVim: cannot run /bin/sh\n");
}

    static void
parent_unix(int argc, char **argv)
{
    sup_sess_T	*s;
    int		i;

    g_argc = argc;
    g_argv = argv;
    {
	long	m = sysconf(_SC_OPEN_MAX);

	/* Closing every descriptor up to a huge limit would slow each fork. */
	if (m > 0)
	    close_lim = m > 4096 ? 4096 : (m < 256 ? 256 : (int)m);
    }
    if (!self_exe(argv[0]))
	return;
    if (getcwd(start_cwd, sizeof start_cwd) == NULL)
	return;
    scan_stale();
    read_host_size();
    make_token();
    table_buf = calloc(1, SUP_TABLE);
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
    sup_note_comp();
    while (!stop_loop)
    {
	sup_note_comp();
	fd_set		rf, wf;
	int		maxfd = -1;
	int		pr;
	sup_sess_T	*as;

	quit_tick();
	pull_attached();
	sync_timeout();
	flush_output();
	flush_input();
	serve_turn(NULL);
	/* select(), not poll(): poll() does not work on a tty on macOS. */
	FD_ZERO(&rf);
	FD_ZERO(&wf);
#define SUP_WATCH(set, f) do { FD_SET((f), &(set)); \
	if ((f) > maxfd) maxfd = (f); } while (0)
	if (in_len < sizeof inbuf / 2)
	    SUP_WATCH(rf, STDIN_FILENO);
	if (out_off < out_len)
	    SUP_WATCH(wf, STDOUT_FILENO);
	/* Keys the editor did not take yet: wait for room on its pty. */
	as = sup_find(attached_id);
	if (in_len > 0 && as != NULL && as->p.master >= 0
					    && as->p.master < FD_SETSIZE)
	    SUP_WATCH(wf, as->p.master);
	SUP_WATCH(rf, wake_rd);
	SUP_WATCH(rf, sig_rd);
	SUP_WATCH(rf, job_rd);
	SUP_WATCH(rf, listen_fd);
	for (i = 0; i < SUP_LINK; ++i)
	{
	    if (!links[i].used)
		continue;
	    SUP_WATCH(rf, links[i].fd);
	    if (links[i].out_off < links[i].out_len)
		SUP_WATCH(wf, links[i].fd);
	}
	if (serve_fd >= 0)
	{
	    SUP_WATCH(rf, serve_fd);
	    if (serve_out_len > 0)
		SUP_WATCH(wf, serve_fd);
	}
#undef SUP_WATCH
	{
	    struct timeval	tv;
	    struct timeval	*tvp = NULL;

	    /* A held frame wakes the wait so a missing end marker can time out. */
	    if (sync_on || quit_timeout() >= 0)
	    {
		tv.tv_sec = 0;
		tv.tv_usec = 50000;
		tvp = &tv;
	    }
	    pr = select(maxfd + 1, &rf, &wf, NULL, tvp);
	}
	if (pr < 0)
	{
	    if (errno == EINTR)
		continue;
	    break;
	}
	if (FD_ISSET(STDIN_FILENO, &rf))
	    read_stdin();
	if (FD_ISSET(STDOUT_FILENO, &wf))
	    flush_output();
	if (FD_ISSET(sig_rd, &rf))
	{
	    char	b[64];
	    ssize_t	n;
	    int		fatal = 0, winch = 0, chld = 0, tstp = 0;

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
		    else if (b[k] == 'z')
			tstp = 1;
		}
	    }
	    if (tstp)
		suspend_self();
	    if (winch)
		resize_all();
	    if (chld)
	    {
		for (i = 0; i < SUP_MAX; ++i)
		    if (sess[i].alive)
			consider_dead(&sess[i]);
		serve_reap();
	    }
	    if (fatal)
		stop_loop = 1;
	}
	if (FD_ISSET(wake_rd, &rf))
	{
	    char	b[64];

	    while (read(wake_rd, b, sizeof b) > 0)
		;
	    for (i = 0; i < SUP_MAX; ++i)
		if (sess[i].alive && flag_get(&sess[i].p.eof_flag))
		    consider_dead(&sess[i]);
	}
	if (FD_ISSET(job_rd, &rf))
	{
	    char	b[32];

	    while (read(job_rd, b, sizeof b) > 0)
		;
	    if (job_live)
		finish_job();
	}
	if (FD_ISSET(listen_fd, &rf))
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
	    int		lfd;

	    if (!links[i].used)
		continue;
	    lfd = links[i].fd;
	    if (FD_ISSET(lfd, &rf))
		link_read(&links[i]);
	    /* A link closed above may have given its number to a new one. */
	    if (links[i].used && links[i].fd == lfd && FD_ISSET(lfd, &wf))
		link_try_send(&links[i]);
	}
	serve_turn(&rf);
	if (!any_alive())
	    stop_loop = 1;
    }
    serve_close();
    kill_children();
    for (i = 0; i < SUP_MAX; ++i)
	if (sess[i].thread_live || sess[i].alive)
	    sup_note_death(&sess[i]);
    drain_jobs();
    raw_leave();
    report_print();
    if (listen_fd >= 0)
	close(listen_fd);
    if (exec_cmd[0] != '\0')
	exec_command();
    exit(exit_status);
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
    if (sock_event != NULL)
	WSAEventSelect(fd, (WSAEVENT)sock_event, FD_ACCEPT);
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
    for (i = 0; i < g_argc; ++i)
	if (!win_add_arg(cmd, cap, &u, g_argv[i]))
	{
	    free(cmd);
	    return NULL;
	}
    if (!win_add_arg(cmd, cap, &u, "--avim-compositor"))
    {
	free(cmd);
	return NULL;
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
	snprintf(port, sizeof port, "%lu", (unsigned long)GetCurrentProcessId());
	SetEnvironmentVariableA("AVIM_SESSION_LEADER", port);
    }
    {
	char	path[SUP_PATH + 32];

	state_path(s, path, sizeof path);
	SetEnvironmentVariableA("AVIM_SESSION_STATE", path);
	SetEnvironmentVariableA("AVIM_SESSION_RESTORE",
						s->restored ? "1" : "0");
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
    SetEnvironmentVariableA("AVIM_SESSION_LEADER", NULL);
    SetEnvironmentVariableA("AVIM_SESSION_STATE", NULL);
    SetEnvironmentVariableA("AVIM_SESSION_RESTORE", NULL);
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
    s->p.job = CreateJobObjectA(NULL, NULL);
    if (s->p.job != NULL)
    {
	/* When this parent dies, however it dies, the editor and what it
	 * started go with it.  A Unix parent gets that from the pty. */
	JOBOBJECT_EXTENDED_LIMIT_INFORMATION	lim;

	memset(&lim, 0, sizeof lim);
	lim.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
	SetInformationJobObject(s->p.job, JobObjectExtendedLimitInformation,
							    &lim, sizeof lim);
	if (!AssignProcessToJobObject(s->p.job, pi.hProcess))
	{
	    CloseHandle(s->p.job);
	    s->p.job = NULL;
	}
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
    static WCHAR hi_surrogate;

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
	/* UTF-8 for what ConPTY will hand to the child.  A character past
	 * the BMP arrives as two surrogate halves, one event each. */
	unsigned long	cp = ch;

	if (ch >= 0xD800 && ch < 0xDC00)
	{
	    hi_surrogate = ch;
	    return;
	}
	if (ch >= 0xDC00 && ch < 0xE000)
	{
	    if (hi_surrogate == 0)
		return;
	    cp = 0x10000 + (((unsigned long)hi_surrogate - 0xD800) << 10)
							    + (ch - 0xDC00);
	    hi_surrogate = 0;
	}
	if (cp < 0x800)
	{
	    buf[0] = (char)(0xc0 | (cp >> 6));
	    buf[1] = (char)(0x80 | (cp & 0x3f));
	    n = 2;
	}
	else if (cp < 0x10000)
	{
	    buf[0] = (char)(0xe0 | (cp >> 12));
	    buf[1] = (char)(0x80 | ((cp >> 6) & 0x3f));
	    buf[2] = (char)(0x80 | (cp & 0x3f));
	    n = 3;
	}
	else
	{
	    buf[0] = (char)(0xf0 | (cp >> 18));
	    buf[1] = (char)(0x80 | ((cp >> 12) & 0x3f));
	    buf[2] = (char)(0x80 | ((cp >> 6) & 0x3f));
	    buf[3] = (char)(0x80 | (cp & 0x3f));
	    n = 4;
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
	{
	    WORD	r, rep = rec[i].Event.KeyEvent.wRepeatCount;

	    /* A held key is one record with a count. */
	    if (rep == 0)
		rep = 1;
	    if (rep > 64)
		rep = 64;
	    for (r = 0; r < rep; ++r)
		win_encode_key(&rec[i].Event.KeyEvent);
	}
    }
}

    static BOOL WINAPI
win_ctrl(DWORD type)
{
    if (type == CTRL_C_EVENT || type == CTRL_BREAK_EVENT
	    || type == CTRL_CLOSE_EVENT || type == CTRL_LOGOFF_EVENT
	    || type == CTRL_SHUTDOWN_EVENT)
    {
	stop_loop = 1;
	if (wake_event != NULL)
	    SetEvent(wake_event);
	/* The system ends the process when this returns for these three.
	 * Give the main thread the time it has to stop the editors and
	 * restore the console. */
	if ((type == CTRL_CLOSE_EVENT || type == CTRL_LOGOFF_EVENT
			|| type == CTRL_SHUTDOWN_EVENT) && exit_event != NULL)
	    WaitForSingleObject(exit_event, 4000);
	return TRUE;
    }
    return FALSE;
}

/* Accept, read and send on the sockets that are ready.  A zero timeout, so
 * it never sleeps: sock_event wakes the wait when one needs this. */
    static void
win_service_sockets(void)
{
    WSAPOLLFD	pf[SUP_LINK + 1];
    int		pi[SUP_LINK + 1];
    int		np = 0;
    int		i;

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
    if (np == 0 || WSAPoll(pf, np, 0) <= 0)
	return;
    for (i = 0; i < np; ++i)
    {
	if (pi[i] < 0)
	{
	    if (pf[i].revents & POLLIN)
	    {
		for (;;)
		{
		    SOCKET	fd = accept(win_listen, NULL, NULL);

		    if (fd == INVALID_SOCKET)
			break;
		    (void)link_new(fd);
		}
	    }
	    continue;
	}
	/* A link closed above may have been given to a new socket. */
	if (!links[pi[i]].used || links[pi[i]].fd != pf[i].fd)
	    continue;
	if (pf[i].revents & (POLLIN | POLLHUP | POLLERR))
	    link_read(&links[pi[i]]);
	if (links[pi[i]].used && links[pi[i]].fd == pf[i].fd
						&& (pf[i].revents & POLLOUT))
	    link_try_send(&links[pi[i]]);
    }
}

    static void
parent_win(int argc, char **argv)
{
    sup_sess_T	*s;
    HANDLE	out_h;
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
    table_buf = calloc(1, SUP_TABLE);
    if (table_buf == NULL)
	return;
    wake_event = CreateEvent(NULL, FALSE, FALSE, NULL);
    sock_event = CreateEvent(NULL, FALSE, FALSE, NULL);
    exit_event = CreateEvent(NULL, TRUE, FALSE, NULL);
    if (wake_event == NULL || sock_event == NULL || exit_event == NULL)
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
    out_h = GetStdHandle(STD_OUTPUT_HANDLE);
    GetConsoleMode(con_in, &con_in_mode);
    GetConsoleMode(out_h, &con_out_mode);
    /* The editors write UTF-8.  The console reads it with its code page. */
    con_in_cp = GetConsoleCP();
    con_out_cp = GetConsoleOutputCP();
    SetConsoleOutputCP(CP_UTF8);
    SetConsoleCP(CP_UTF8);
    SetConsoleMode(out_h, con_out_mode | ENABLE_VIRTUAL_TERMINAL_PROCESSING);
    host_write_all("\033[?1049h", 8);
    /* With VT input the console hands over the bytes a terminal sends: keys,
     * the mouse and a paste reach the editor the way they do on Unix. */
    if (!SetConsoleMode(con_in, ENABLE_WINDOW_INPUT | ENABLE_EXTENDED_FLAGS
					| ENABLE_VIRTUAL_TERMINAL_INPUT))
	SetConsoleMode(con_in, ENABLE_WINDOW_INPUT | ENABLE_EXTENDED_FLAGS);
    SetConsoleCtrlHandler(win_ctrl, TRUE);
    con_raw = 1;
    while (!stop_loop)
    {
	HANDLE	wait[SUP_MAX + 3];
	int	map[SUP_MAX + 3];
	int	nw = 0;
	DWORD	wr;

	quit_tick();
	pull_attached();
	sync_timeout();
	flush_output();
	flush_input();
	win_service_sockets();
	if (job_live)
	{
	    if (!job_threaded
		    || WaitForSingleObject(job_thread, 0) == WAIT_OBJECT_0)
		finish_job();
	}
	wait[nw] = wake_event;
	map[nw] = -1;
	++nw;
	wait[nw] = con_in;
	map[nw] = -2;
	++nw;
	wait[nw] = sock_event;
	map[nw] = -3;
	++nw;
	for (i = 0; i < SUP_MAX && nw < SUP_MAX + 3; ++i)
	{
	    if (!sess[i].alive || sess[i].p.proc == NULL)
		continue;
	    wait[nw] = sess[i].p.proc;
	    map[nw] = i;
	    ++nw;
	}
	/* Output, keys, a socket and an exit each have a handle, so the wait
	 * does not run on a timer.  The timeout only covers a socket event
	 * that was consumed with no data left to take. */
	wr = WaitForMultipleObjects(nw, wait, FALSE,
				sync_on || quit_timeout() >= 0 ? 50 : 500);
	if (wr == WAIT_TIMEOUT || wr == WAIT_FAILED)
	    continue;
	if (wr >= WAIT_OBJECT_0 && wr < WAIT_OBJECT_0 + (DWORD)nw)
	{
	    int	which = map[wr - WAIT_OBJECT_0];

	    if (which == -2)
		win_read_console();
	    else if (which >= 0)
	    {
		DWORD	code = 0;

		if (GetExitCodeProcess(sess[which].p.proc, &code)
			&& code != STILL_ACTIVE && sess[which].id == 1)
		    exit_status = (int)code;
		if (sess[which].link >= 0)
		    link_read(&links[sess[which].link]);
		sup_note_death(&sess[which]);
	    }
	    else if (which == -1)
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
	SetConsoleMode(out_h, con_out_mode);
	if (con_in_cp != 0)
	    SetConsoleCP(con_in_cp);
	if (con_out_cp != 0)
	    SetConsoleOutputCP(con_out_cp);
    }
    report_print();
    if (win_listen != INVALID_SOCKET)
	closesocket(win_listen);
    SetEvent(exit_event);
    exit(exit_status);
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
		|| strcmp(a, "--avim-compositor") == 0
		|| strcmp(a, "--avim-agent") == 0
		|| strcmp(a, "--avim-server") == 0
		|| strcmp(a, "--avim-preview") == 0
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
    int		mine = 0;

    for (i = 1, j = 1; i < *argc; ++i)
    {
	if (strcmp(argv[i], "--avim-compositor") == 0)
	    continue;
	if (strcmp(argv[i], "--avim-session") == 0)
	{
	    mine = 1;
	    continue;
	}
	argv[j++] = argv[i];
    }
    argv[j] = NULL;
    *argc = j;
    if (mine)
    {
	/* Mark this process as the editor the parent started.  The session
	 * variables are inherited by everything that runs inside it, such as
	 * an editor started from the shell in the Main Panel for a commit
	 * message.  That one has the variables but another pid. */
	char	pidbuf[32];

#ifdef _WIN32
	snprintf(pidbuf, sizeof pidbuf, "%lu", (unsigned long)GetCurrentProcessId());
	_putenv_s("AVIM_SESSION_PID", pidbuf);
#else
	snprintf(pidbuf, sizeof pidbuf, "%ld", (long)getpid());
	setenv("AVIM_SESSION_PID", pidbuf, 1);
#endif
    }
}

    void
avimsup_maybe_run(int argc, char **argv)
{
    if (avimcomp_wanted(argc, argv))
	avimcomp_run(argc, argv);
    if (avimagent_wanted(argc, argv))
	avimagent_run(argc, argv);
    if (avimserver_wanted(argc, argv))
	avimserver_run(argv[0]);
    if (avimpreview_wanted(argc, argv))
	avimpreview_run(argv[0]);
    if (sup_skip(argc, argv))
	return;
#ifndef _WIN32
    parent_unix(argc, argv);
#else
    parent_win(argc, argv);
#endif
}
