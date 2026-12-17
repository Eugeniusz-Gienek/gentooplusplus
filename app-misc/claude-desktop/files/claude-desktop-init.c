/*
 * sandbox-init - first process inside the Claude Desktop sandbox.
 * Part of app-misc/claude-desktop[hardened] (gentooplusplus overlay).
 *
 * Starts the app, forwards termination signals to it and reaps orphaned
 * processes. When the app restarts itself ("Restart Claude"), its relaunch
 * helper waits for the old process to end and then starts a new one; without
 * this init the sandbox would end together with the old process and take the
 * helper with it. sandbox-init keeps the sandbox while a relaunch helper is
 * running and follows the new app process. When the app ends without a
 * restart, sandbox-init exits with the app's status and bubblewrap ends the
 * remaining processes.
 *
 * Usage: sandbox-init [--] COMMAND [ARGS...]
 *
 * Distributed under the terms of the GNU General Public License v2
 */
#define _GNU_SOURCE
#include <ctype.h>
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/prctl.h>
#include <sys/syscall.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

#define TICK_MS 250
#define RELAUNCH_LIMIT_S 60 /* the helper must start the new app within this */
#define HELPER_GRACE_S 2    /* new app may appear shortly after the helper ends */

static const char *app_path;

/*
 * Nothing the launcher had open is meant for the app: it closes its own
 * descriptors before the sandbox starts, but one it inherited itself (from a
 * terminal or the program that started it) would otherwise pass through
 * bubblewrap into the sandbox.
 */
static void close_inherited(void)
{
#ifdef __NR_close_range
	if (syscall(__NR_close_range, 3U, ~0U, 0U) == 0)
		return;
#endif
	long max = sysconf(_SC_OPEN_MAX);
	if (max < 0 || max > 65536)
		max = 65536;
	for (int fd = 3; fd < max; fd++)
		close(fd);
}

static double now_s(void)
{
	struct timespec ts;
	clock_gettime(CLOCK_MONOTONIC, &ts);
	return (double)ts.tv_sec + (double)ts.tv_nsec / 1e9;
}

/* Reads /proc/PID/cmdline; returns the length, 0 if unavailable. */
static size_t read_cmdline(pid_t pid, char *buf, size_t size)
{
	char path[64];
	snprintf(path, sizeof(path), "/proc/%d/cmdline", (int)pid);
	int fd = open(path, O_RDONLY | O_CLOEXEC);
	if (fd < 0)
		return 0;
	size_t len = 0;
	while (len < size - 1) {
		ssize_t n = read(fd, buf + len, size - 1 - len);
		if (n <= 0)
			break;
		len += (size_t)n;
	}
	close(fd);
	buf[len] = '\0';
	return len;
}

enum kind { OTHER, APP_MAIN, RELAUNCHER };

static enum kind classify(pid_t pid)
{
	static char buf[65536];
	size_t len = read_cmdline(pid, buf, sizeof(buf));
	if (len == 0)
		return OTHER;
	int argv0_is_app = strcmp(buf, app_path) == 0;
	int typed = 0;
	for (size_t off = 0; off < len; off += strlen(buf + off) + 1) {
		const char *arg = buf + off;
		if (strncmp(arg, "--after-exit=", 13) == 0 || strcmp(arg, "--type=relauncher") == 0)
			return RELAUNCHER;
		if (strncmp(arg, "--type=", 7) == 0)
			typed = 1;
	}
	return argv0_is_app && !typed ? APP_MAIN : OTHER;
}

/* Scans the processes of this PID namespace. */
static void scan(pid_t *app_main, int *relaunchers)
{
	*app_main = 0;
	*relaunchers = 0;
	DIR *d = opendir("/proc");
	if (!d)
		return;
	struct dirent *e;
	pid_t self = getpid();
	while ((e = readdir(d)) != NULL) {
		if (!isdigit((unsigned char)e->d_name[0]))
			continue;
		pid_t pid = (pid_t)atoi(e->d_name);
		if (pid <= 1 || pid == self)
			continue;
		switch (classify(pid)) {
		case APP_MAIN:
			if (*app_main == 0 || pid < *app_main)
				*app_main = pid;
			break;
		case RELAUNCHER:
			(*relaunchers)++;
			break;
		default:
			break;
		}
	}
	closedir(d);
}

static int exit_code(int status)
{
	if (WIFEXITED(status))
		return WEXITSTATUS(status);
	if (WIFSIGNALED(status))
		return 128 + WTERMSIG(status);
	return 1;
}

int main(int argc, char **argv)
{
	int first = 1;
	if (first < argc && strcmp(argv[first], "--") == 0)
		first++;
	if (first >= argc) {
		fprintf(stderr, "usage: sandbox-init [--] COMMAND [ARGS...]\n");
		return 2;
	}
	app_path = argv[first];
	close_inherited();

	sigset_t set, old;
	sigemptyset(&set);
	sigaddset(&set, SIGCHLD);
	sigaddset(&set, SIGTERM);
	sigaddset(&set, SIGINT);
	sigaddset(&set, SIGHUP);
	sigaddset(&set, SIGQUIT);
	sigprocmask(SIG_BLOCK, &set, &old);

	/* Orphans, such as the relaunch helper, become children of this process. */
	if (prctl(PR_SET_CHILD_SUBREAPER, 1, 0, 0, 0) != 0)
		perror("claude-desktop: sandbox-init: PR_SET_CHILD_SUBREAPER");

	pid_t main_pid = fork();
	if (main_pid < 0) {
		perror("claude-desktop: sandbox-init: fork");
		return 1;
	}
	if (main_pid == 0) {
		sigprocmask(SIG_SETMASK, &old, NULL);
		execvp(argv[first], argv + first);
		fprintf(stderr, "claude-desktop: cannot run %s: %s\n", argv[first], strerror(errno));
		_exit(127);
	}

	/*
	 * waiting: the app process ended while a relaunch helper runs; wait for the
	 * new app process. An adopted app (one started by a helper) may be a
	 * grandchild: its end is noticed when its command line disappears, and the
	 * helper's exit status stands for it.
	 */
	int quitting = 0, last_status = 0, adopted = 0, waiting = 0, gone_adopted = 0, helper_any = 0;
	double wait_since = 0, helper_seen = 0;
	for (;;) {
		struct timespec tick = { 0, TICK_MS * 1000000L };
		siginfo_t info;
		int sig = sigtimedwait(&set, &info, &tick);
		if (sig == SIGTERM || sig == SIGINT || sig == SIGHUP || sig == SIGQUIT) {
			quitting = 1;
			if (main_pid > 0)
				kill(main_pid, sig);
			else
				return exit_code(last_status);
		}

		int status, gone = 0;
		pid_t pid;
		while ((pid = waitpid(-1, &status, WNOHANG)) > 0) {
			if (pid == main_pid) {
				last_status = status;
				gone = 1;
			} else if (adopted || waiting) {
				last_status = status; /* a relaunch helper */
			}
		}
		if (adopted && main_pid > 0 && !gone && classify(main_pid) != APP_MAIN)
			gone = 1;
		if (gone) {
			if (quitting)
				return exit_code(last_status);
			gone_adopted = adopted;
			main_pid = 0;
			waiting = 1;
			helper_any = 0;
			wait_since = helper_seen = now_s();
		}
		if (!waiting)
			continue;

		pid_t next;
		int helpers;
		scan(&next, &helpers);
		double t = now_s();
		if (next > 0) {
			main_pid = next;
			adopted = 1;
			waiting = 0;
			continue;
		}
		if (helpers > 0) {
			helper_seen = t;
			helper_any = 1;
		} else if (!helper_any || gone_adopted || t - helper_seen > HELPER_GRACE_S) {
			return exit_code(last_status); /* ended without a restart */
		}
		if (t - wait_since > RELAUNCH_LIMIT_S)
			return exit_code(last_status);
	}
}
